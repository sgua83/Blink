module bootstrap.msvc_link;
import blink.windows.path_core;
import bootstrap.bindings;
import bootstrap.coff_write;
import bootstrap.combine;
import bootstrap.host_sdk;
import bootstrap.host_file;
import bootstrap.metadata;
import bootstrap.native_import;
import bootstrap.native_select_types;
import bootstrap.native_resources;
import bootstrap.object_store;
import bootstrap.pe;
import bootstrap.plugin_paths;
import bootstrap.runtime_report;
import blink.windows.directory;
import blink.windows.environment;
import blink.windows.error;
import blink.windows.file_native;
import blink.windows.memory;
import blink.windows.native_rows;
import blink.windows.system;

enum LinkInputKind:u32 { Archive=0; Code=1; Imports=2; Resources=3; };
struct LinkArchive { HostFilePart bytes; usize libraries; usize exports; };
struct LinkBindings { MetadataBytes header; MetadataBytes rust; MetadataBytes prefix; };

const u32 ERROR_NOT_ENOUGH_MEMORY=8;
const u32 UTF8=65001;
const u32 REJECT_INVALID_UTF16=128;

address advance(address source,usize offset) on cpu {
    return unsafe_address(address_bits(source)+offset);
}

address allocate(usize bytes) on cpu {
    if(bytes==0u64){return address();}
    let result=alloc_bytes(u64(bytes));
    if(address_bits(result)==0u64){abort_memory();}
    return result;
}

UnitSpan empty_span() on cpu {return UnitSpan(address(),0u64);}

u16 unit_at(UnitSpan view,usize index) on cpu {
    return unsafe_position<u16>(advance(view.data,index*2u64));
}

enum HostText:u32 { LinkOutput=0; InstallationPath=1; ToolVersion=2; };

struct SdkVersionResult { u32 units; u32 status; };

struct MsvcTools {
    array<UnitSpan,4> paths;
    HostProcessOutput output;
    MsvcDiscovery failure;
    u32 status;
};

const u32 ERROR_FILE_NOT_FOUND = 2;
const u32 ERROR_NO_MORE_FILES = 18;
const u32 FILE_ATTRIBUTE_DIRECTORY = 0x10;
const handle HKEY_LOCAL_MACHINE = unsafe_handle(0xffffffff80000002u64);
const u32 READ_64BIT_STRING = 0x10010002;

HostWide read_sdk_root() on cpu {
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
    if (address_bits(path) == 0) { return HostWide(address(), 0, 0, i32(ERROR_NOT_ENOUGH_MEMORY)); }

    status = RegGetValueW(HKEY_LOCAL_MACHINE, key_address, name_address, READ_64BIT_STRING,
        address(), path, size);
    if (status != i32(0)) {
        HeapFree(heap, 0, path);
        return HostWide(address(), 0, 0, status);
    }
    return HostWide(path, 0, size / 2 - 1, i32(0));
}

bool version_space(u32 unit) on cpu {
    return (unit >= 0x9 && unit <= 0xd) || unit == 0x20 || unit == 0x85 || unit == 0xa0
        || unit == 0x1680 || (unit >= 0x2000 && unit <= 0x200a) || unit == 0x2028
        || unit == 0x2029 || unit == 0x202f || unit == 0x205f || unit == 0x3000;
}

HostWide decode_host_text(address input, i32 bytes, HostText kind) on cpu {
    u32 page = kind == HostText::LinkOutput ? 0 : 65001;
    i32 capacity = MultiByteToWideChar(page, 8, input, bytes, address(), i32(0));
    if (capacity == i32(0)) { return HostWide(address(), 0, 0, i32(GetLastError())); }

    handle heap = GetProcessHeap();
    address data = HeapAlloc(heap, 0, usize(capacity) * 2u64);
    if (address_bits(data) == 0) { return HostWide(address(), 0, 0, i32(ERROR_NOT_ENOUGH_MEMORY)); }
    i32 count = MultiByteToWideChar(page, 8, input, bytes, data, capacity);
    if (count == i32(0)) {
        i32 status = i32(GetLastError());
        HeapFree(heap, 0, data);
        return HostWide(address(), 0, 0, status);
    }

    u32 first = 0;
    u32 end = u32(count);
    let text = UnitSpan(data,u64(count));
    if (kind == HostText::ToolVersion) {
        while (first < end && version_space(u32(unit_at(text,usize(first))))) { first += 1; }
        while (first < end && version_space(u32(unit_at(text,usize(end - 1))))) { end -= 1; }
    } else if (kind == HostText::InstallationPath) {
        while (end > 0) {
            u32 unit = u32(unit_at(text,usize(end - 1)));
            if (unit != 13 && unit != 10) { break; }
            end -= 1;
        }
    }
    return HostWide(data, first, end - first, i32(0));
}

struct VersionPart {
    u32 value;
    usize next;
    bool valid;
};

u32 version_unit(UnitSpan name, usize index) on cpu {
    return u32(unit_at(name,index));
}

VersionPart version_part(UnitSpan name, usize start) on cpu {
    usize index = start;
    if (index < name.length && version_unit(name, index) == 43) { index += 1u64; }
    usize first_digit = index;
    u32 number = 0;
    while (index < name.length) {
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

bool select_sdk_version(UnitSpan name, UnitSpan selected) on cpu {
    usize index = 0u64;
    usize selected_index = 0u64;
    bool equal_prefix = selected.length != 0u64;
    while (index <= name.length) {
        VersionPart part = version_part(name, index);
        if (!part.valid) { return false; }
        if (equal_prefix && selected_index <= selected.length) {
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
    return !equal_prefix || selected_index > selected.length;
}

SdkVersionResult find_sdk_version(address pattern, usize units, address selected) on cpu {
    NativePath path = native_path(pattern, units, true);
    if (path.status != 0) { return SdkVersionResult(0, path.status); }
    FindData data;
    // FindExInfoBasic omits the unused alternate filename.
    handle search = FindFirstFileExW(path.name, i32(1), data, i32(0), address(), 0);
    u32 open_status = search == INVALID_HANDLE_VALUE ? GetLastError() : 0;
    release_native_path(path);
    if (search == INVALID_HANDLE_VALUE) {
        if (open_status == ERROR_FILE_NOT_FOUND) { return SdkVersionResult(0, 0); }
        return SdkVersionResult(0, open_status);
    }

    usize selected_units = 0u64;
    i32 more = i32(1);
    while (more != i32(0)) {
        if ((data.attributes & FILE_ATTRIBUTE_DIRECTORY) != 0) {
            address name = address_of(data.name[0]);
            UnitSpan entry = UnitSpan(name, 0u64);
            while (version_unit(entry, entry.length) != 0) { entry.length += 1u64; }
            if (select_sdk_version(entry, UnitSpan(selected, selected_units))) {
                usize index = 0u64;
                while (index < entry.length) {
                    address unit = unsafe_address(address_bits(selected) + index * 2u64);
                    unsafe_position<u16>(unit) = u16(version_unit(entry, index));
                    index += 1u64;
                }
                selected_units = entry.length;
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

UnitSpan empty_tool_path() on cpu { return UnitSpan(address(),0u64); }

void release_tool_path(UnitSpan path) on cpu {
    if(address_bits(path.data)!=0u64){release_host_wide(path.data);}
}

UnitSpan join_tool_literal<const N:u32>(UnitSpan base,read array<u8,N> tail) on cpu {
    array<u16,N> units=array<u16,N>(u16(0));
    for(index in 0..N){units[index]=u16(tail[index]);}
    return join_tool_path(base,UnitSpan(address_of(units[0]),u64(N)));
}

UnitSpan decoded_units(HostWide text) on cpu {
    return UnitSpan(unsafe_address(address_bits(text.data)+u64(text.first)*2u64),u64(text.units));
}

void release_tool_bytes(HostBytes bytes) on cpu {
    if(address_bits(bytes.data)!=0u64){release_host_bytes(bytes.data);}
}

bool tool_path_has_nul(UnitSpan path) on cpu {
    usize index=0u64;
    while(index<path.length){
        if(unit_at(path,index)==u16(0)){return true;}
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
    HostBytes bytes=input.bytes;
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

MsvcTools discover_msvc_tools(UnitSpan program_files) on cpu {
    HostBytes empty=HostBytes(address(),0u64,HostReadError(0,0));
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

struct MsvcText { u64 start; u64 units; };
struct MsvcWide { address data; u64 units; };
struct MsvcGroup { address spans; u64 count; };
struct MsvcArguments {
    address text;
    MsvcWide output;
    MsvcGroup inputs;
    MsvcWide import_library;
    MsvcGroup search_paths;
    MsvcGroup libraries;
    MsvcGroup exports;
    u64 stack_reserve;
};
// Paths borrow MsvcWide rows. Libraries and exports use MsvcText ranges into
// the caller's encoded names. The caller owns those inputs and the output.
struct MsvcWriter { address data; u64 units; };

void msvc_unit(inout MsvcWriter writer, u16 value) on cpu {
    unsafe_position<u16>(unsafe_address(address_bits(writer.data) + writer.units * 2u64)) = value;
    writer.units += 1u64;
}

void msvc_ascii<const N:u32 in {4,5,6,7,8,9,12,18}>(inout MsvcWriter writer, read array<u8,N> text) on cpu {
    u32 index = 0;
    while (index < N) {
        msvc_unit(writer, u16(text[index]));
        index += 1;
    }
}

void msvc_flag<const N:u32 in {4,6,7,8,9,12,18}>(inout MsvcWriter writer, read array<u8,N> flag) on cpu {
    msvc_ascii(writer, flag);
    msvc_unit(writer, u16(0));
}

void msvc_wide(inout MsvcWriter writer, MsvcWide span) on cpu {
    u64 index = 0u64;
    while (index < span.units) {
        address unit = unsafe_address(address_bits(span.data) + index * 2u64);
        msvc_unit(writer, unsafe_position<u16>(unit));
        index += 1u64;
    }
    msvc_unit(writer, u16(0));
}

void msvc_text(inout MsvcWriter writer, address text, MsvcText span) on cpu {
    address first = unsafe_address(address_bits(text) + span.start * 2u64);
    msvc_wide(writer, MsvcWide(first, span.units));
}

MsvcWide msvc_path(MsvcGroup group, u64 index) on cpu {
    return unsafe_position<MsvcWide>(
        unsafe_address(address_bits(group.spans) + index * size_of<MsvcWide>()));
}

MsvcText msvc_span(MsvcGroup group, u64 index) on cpu {
    return unsafe_position<MsvcText>(
        unsafe_address(address_bits(group.spans) + index * size_of<MsvcText>()));
}

void msvc_decimal(inout MsvcWriter writer, u64 number) on cpu {
    u64 value = number;
    u64 scale = 10000000000000000000u64;
    bool started = false;
    while (scale != 0u64) {
        u64 digit = value / scale;
        started = started || digit != 0u64;
        if (started) { msvc_unit(writer, u16(48u64 + digit)); }
        value -= digit * scale;
        scale /= 10u64;
    }
    msvc_unit(writer, u16(0));
}

u64 write_msvc_arguments(MsvcArguments input, address output) on cpu {
    MsvcWriter writer = MsvcWriter(output, 0u64);
    msvc_flag(writer, "/NOLOGO");
    msvc_flag(writer, "/MACHINE:X64");
    msvc_flag(writer, "/OPT:REF");
    msvc_flag(writer, "/OPT:ICF");
    msvc_flag(writer, "/NOEXP");
    msvc_ascii(writer, "/OUT:");
    msvc_wide(writer, input.output);
    u64 index = 0u64;
    while (index < input.inputs.count) {
        msvc_wide(writer, msvc_path(input.inputs, index));
        index += 1u64;
    }
    if (input.stack_reserve == 0u64) {
        msvc_flag(writer, "/DLL");
    } else {
        msvc_flag(writer, "/SUBSYSTEM:CONSOLE");
        msvc_ascii(writer, "/STACK:");
        msvc_decimal(writer, input.stack_reserve);
    }
    if (input.import_library.units == 0u64) {
        msvc_flag(writer, "/NOIMPLIB");
    } else {
        msvc_ascii(writer, "/IMPLIB:");
        msvc_wide(writer, input.import_library);
    }
    index = 0u64;
    while (index < input.search_paths.count) {
        msvc_ascii(writer, "/LIBPATH:");
        msvc_wide(writer, msvc_path(input.search_paths, index));
        index += 1u64;
    }
    index = 0u64;
    while (index < input.libraries.count) {
        msvc_text(writer, input.text, msvc_span(input.libraries, index));
        index += 1u64;
    }
    index = 0u64;
    while (index < input.exports.count) {
        msvc_ascii(writer, "/EXPORT:");
        msvc_text(writer, input.text, msvc_span(input.exports, index));
        index += 1u64;
    }
    return writer.units;
}

UnitSpan path_at(MsvcGroup view,usize index) on cpu {
    return unsafe_position<UnitSpan>(advance(view.spans,index*size_of<UnitSpan>()));
}

MsvcName name_at(MsvcGroup view,usize index) on cpu {
    return unsafe_position<MsvcName>(advance(view.spans,index*size_of<MsvcName>()));
}

bool has_nul(UnitSpan value) on cpu {
    usize index=0u64;
    while(index<value.length){
        if(unit_at(value,index)==u16(0)){return true;}
        index+=1u64;
    }
    return false;
}

struct WideWriter { address data; usize length; };

void put_unit(inout WideWriter writer,u16 value) on cpu {
    unsafe_position<u16>(advance(writer.data,writer.length*2u64))=value;
    writer.length+=1u64;
}

void put_wide(inout WideWriter writer,UnitSpan span) on cpu {
    usize index=0u64;
    while(index<span.length){
        put_unit(writer,unit_at(span,index));
        index+=1u64;
    }
}

void put_ascii<const N:u32>(inout WideWriter writer,read array<u8,N> value) on cpu {
    for(index in 0..N){put_unit(writer,u16(value[index]));}
}

void put_number(inout WideWriter writer,u64 value) on cpu {
    array<u8,20> digits=array<u8,20>(u8(0));
    u32 start=19;
    u64 remaining=value;
    for(index in 0..20){
        start=19-index;
        digits[start]=u8(48u64+remaining%10u64);
        remaining/=10u64;
        if(remaining==0u64){break;}
    }
    for(index in start..20){put_unit(writer,u16(digits[index]));}
}

UnitSpan input_name(address output,UnitSpan identity,LinkInputKind kind,usize index) on cpu {
    WideWriter name=WideWriter(output,0u64);
    put_ascii(name,".blink-link-");
    put_wide(name,identity);
    put_ascii(name,"-");
    if(kind==LinkInputKind::Archive){
        put_number(name,index);
        put_ascii(name,".obj");
    } else if(kind==LinkInputKind::Code){
        put_ascii(name,"code-");
        put_number(name,index);
        put_ascii(name,".obj");
    } else if(kind==LinkInputKind::Imports){
        put_ascii(name,"imports.lib");
    } else {
        put_ascii(name,"resources.obj");
    }
    return UnitSpan(output,name.length);
}

usize name_capacity(MsvcGroup names,UnitSpan sdk) on cpu {
    usize capacity=0u64;
    usize index=0u64;
    while(index<names.count){
        let name=name_at(names,index);
        capacity+=name.name.length;
        if(name.sdk_relative!=0u64){capacity+=sdk.length+1u64;}
        index+=1u64;
    }
    return capacity;
}

struct NameStatus { MsvcFailure failure; u32 status; };

NameStatus encode_names(inout WideWriter writer,MsvcGroup names,UnitSpan sdk,address ranges) on cpu {
    usize index=0u64;
    while(index<names.count){
        let name=name_at(names,index);
        let count=name.name.length;
        let first=writer.length;
        usize byte=0u64;
        while(byte<count){
            if(unsafe_position<u8>(advance(name.name.bytes,byte))==u8(0)){
                return NameStatus(MsvcFailure::InvalidText,0);
            }
            byte+=1u64;
        }
        if(count!=0u64){
            // UTF-16 never uses more code units than the original UTF-8 bytes.
            if(count>2147483647u64){return NameStatus(MsvcFailure::TextLength,0);}
            let size=MultiByteToWideChar(65001,8,name.name.bytes,i32(count),
                advance(writer.data,writer.length*2u64),i32(count));
            if(size==i32(0)){return NameStatus(MsvcFailure::TextSystem,GetLastError());}
            if(name.sdk_relative!=0u64){
                let relative=UnitSpan(advance(writer.data,writer.length*2u64),usize(size));
                let path=join_tool_path(sdk,relative);
                if(address_bits(path.data)==0u64){return NameStatus(MsvcFailure::TextSystem,8);}
                put_wide(writer,path);
                release_host_wide(path.data);
            } else {
                writer.length+=usize(size);
            }
        }
        unsafe_position<MsvcText>(advance(ranges,index*size_of<MsvcText>()))=
            MsvcText(first,writer.length-first);
        index+=1u64;
    }
    return NameStatus(MsvcFailure::None,0);
}

UnitSpan import_path(UnitSpan output) on cpu {
    array<u16,3> suffix=array<u16,3>(u16(108),u16(105),u16(98));
    let extension=UnitSpan(address_of(suffix[0]),3u64);
    let plan=extension_prepare(output,extension.length);
    let data=allocate(plan.length*2u64);
    extension_encode(output,extension,plan,data);
    return UnitSpan(data,plan.length);
}

struct PackedArguments { UnitSpan units; NameStatus status; };
struct LinkPaths {
    UnitSpan directory;
    UnitSpan executable;
    UnitSpan output;
    MsvcGroup search_paths;
    UnitSpan identity;
    u64 stack_reserve;
    u32 import_library;
};

PackedArguments pack_arguments(LinkPaths paths,MsvcGroup inputs,MsvcGroup libraries,MsvcGroup exports,
    UnitSpan sdk) on cpu {
    if(has_nul(paths.executable)){
        return PackedArguments(empty_span(),NameStatus(MsvcFailure::InvalidTool,0));
    }
    usize index=0u64;
    usize native_units=paths.output.length;
    while(index<paths.search_paths.count){
        let path=path_at(paths.search_paths,index);
        if(has_nul(path)){return PackedArguments(empty_span(),NameStatus(MsvcFailure::InvalidText,0));}
        native_units+=path.length;
        index+=1u64;
    }
    index=0u64;
    while(index<inputs.count){
        native_units+=path_at(inputs,index).length;
        index+=1u64;
    }
    let library_ranges=allocate(libraries.count*size_of<MsvcText>());
    let export_ranges=allocate(exports.count*size_of<MsvcText>());
    let data=allocate((name_capacity(libraries,sdk)+name_capacity(exports,empty_span()))*2u64);
    WideWriter text=WideWriter(data,0u64);
    NameStatus status=encode_names(text,libraries,sdk,library_ranges);
    if(status.failure==MsvcFailure::None){
        status=encode_names(text,exports,empty_span(),export_ranges);
    }
    UnitSpan result=empty_span();
    if(status.failure==MsvcFailure::None){
        let implib=paths.import_library==0 ? empty_span() : import_path(paths.output);
        let capacity=128u64+text.length+native_units+implib.length+inputs.count+
            paths.search_paths.count*10u64+libraries.count+exports.count*9u64;
        let packed=allocate(capacity*2u64);
        let input=MsvcArguments(text.data,MsvcWide(paths.output.data,paths.output.length),inputs,
            MsvcWide(implib.data,implib.length),paths.search_paths,MsvcGroup(library_ranges,libraries.count),
            MsvcGroup(export_ranges,exports.count),paths.stack_reserve);
        result=UnitSpan(packed,write_msvc_arguments(input,packed));
        free_bytes(implib.data);
    }
    free_bytes(data);
    free_bytes(export_ranges);
    free_bytes(library_ranges);
    return PackedArguments(result,status);
}

struct ArchiveRow { LinkArchive archive; usize object; };
struct LinkSources { MsvcGroup archives; MsvcGroup libraries; MsvcGroup exports; };

ArchiveRow archive_at(address rows,usize index) on cpu {
    return unsafe_position<ArchiveRow>(advance(rows,index*size_of<ArchiveRow>()));
}

SelectObject select_object_at(SelectView view,usize index) on cpu {
    return unsafe_position<SelectObject>(advance(view.objects,index*size_of<SelectObject>()));
}

address source_handle_at(address handles,u64 source) on cpu {
    return unsafe_position<address>(advance(handles,usize(source)*size_of<address>()));
}

SelectExport select_export_at(SelectView view,u64 slot) on cpu {
    return unsafe_position<SelectExport>(advance(view.exports,usize(slot)*size_of<SelectExport>()));
}

LinkSources link_sources(SelectView view,address handles) on cpu {
    usize objects=usize(view.object_count);
    address rows=allocate(objects*size_of<ArchiveRow>());
    usize archives=0u64;
    usize libraries=0u64;
    usize exports=0u64;
    usize index=0u64;
    while(index<objects){
        let selected=select_object_at(view,index);
        if(selected.keep_archive!=0u64){
            let st=unsafe_position<ObjectStore>(source_handle_at(handles,selected.source));
            if(st.has_archive!=0){
                let archive=LinkArchive(
                    HostFilePart(st.archive_bytes.bytes,usize(st.archive_bytes.length)),
                    usize(st.libraries.count),
                    usize(selected.export_count)
                );
                unsafe_position<ArchiveRow>(advance(rows,archives*size_of<ArchiveRow>()))=ArchiveRow(archive,index);
                archives+=1u64;
                libraries+=archive.libraries;
                exports+=archive.exports;
            }
        }
        index+=1u64;
    }
    address library_names=allocate(libraries*size_of<MsvcName>());
    address export_names=allocate(exports*size_of<MsvcName>());
    usize library=0u64;
    usize exported=0u64;
    index=0u64;
    while(index<archives){
        let row=archive_at(rows,index);
        let selected=select_object_at(view,row.object);
        let st=unsafe_position<ObjectStore>(source_handle_at(handles,selected.source));
        usize slot=0u64;
        while(slot<row.archive.libraries){
            let name=unsafe_position<BindingBytes>(advance(st.libraries.data,slot*size_of<BindingBytes>()));
            unsafe_position<MsvcName>(advance(library_names,library*size_of<MsvcName>()))=MsvcName(name,0u64);
            library+=1u64;
            slot+=1u64;
        }
        slot=0u64;
        while(slot<row.archive.exports){
            let name=select_export_at(view,selected.export_start+u64(slot)).name;
            unsafe_position<MsvcName>(advance(export_names,exported*size_of<MsvcName>()))=MsvcName(name,0u64);
            exported+=1u64;
            slot+=1u64;
        }
        index+=1u64;
    }
    return LinkSources(MsvcGroup(rows,archives),MsvcGroup(library_names,libraries),MsvcGroup(export_names,exports));
}

LinkResult link_result(LinkOutputFailure output) on cpu {
    let empty=HostBytes(address(),0u64,HostReadError(0,0));
    return LinkResult(
        HostWriteResult(HostWriteKind::Written,0),
        HostProcessOutput(empty,empty,0,0),
        HostWide(address(),0,0,i32(0)),
        PluginInputIssue(0,0),
        CombineIssue(0u64,CombineName(address(),0u64)),
        0u64,0,0,0,MsvcFailure::None,0,MsvcDiscovery::Found,output,
        ResourceIssue(0u64,BindingBytes(address(),0u64)),
        LinkArchiveStatus(0,0,0)
    );
}

bool process_output_ready(HostProcessOutput output) on cpu {
    return output.status==0 && output.stdout.error.kind==0 && output.stderr.error.kind==0;
}

HostWide decode_diagnostics(HostProcessOutput process) on cpu {
    let bytes=process.stdout.length+process.stderr.length;
    if(bytes==0u64){return HostWide(address(),0,0,i32(0));}
    // The original combined diagnostic is decoded as one stdout/stderr byte stream.
    address joined=address();
    address data=process.stdout.data;
    if(process.stdout.length==0u64){
        data=process.stderr.data;
    } else if(process.stderr.length!=0u64){
        joined=allocate(bytes);
        RtlMoveMemory(joined,process.stdout.data,process.stdout.length);
        RtlMoveMemory(advance(joined,process.stdout.length),process.stderr.data,process.stderr.length);
        data=joined;
    }
    let decoded=decode_host_text(data,i32(bytes),HostText::LinkOutput);
    free_bytes(joined);
    return decoded;
}

struct StagedInputs { address paths; usize count; address filename; UnitSpan directory; UnitSpan identity; };
struct StagedResult { HostWriteResult written; LinkArchiveStatus archive; bool complete; };

HostWriteResult stage_input(inout StagedInputs staged,HostFilePart input,LinkInputKind kind,usize item) on cpu {
    let path=join_tool_path(staged.directory,input_name(staged.filename,staged.identity,kind,item));
    if(path.data==address()){return HostWriteResult(HostWriteKind::OpenError,8);}
    let written=write_host_input(path.data,path.length,input.data,input.bytes);
    if(written.kind==HostWriteKind::OpenError){
        release_host_wide(path.data);
    } else {
        unsafe_position<UnitSpan>(advance(staged.paths,staged.count*size_of<UnitSpan>()))=path;
        staged.count+=1u64;
    }
    return written;
}

StagedResult stage_inputs(inout StagedInputs staged,MsvcGroup archives,read SelectView view,
    BindingBytes runtime_library,HostFilePart resources) on cpu {
    let ok_write=HostWriteResult(HostWriteKind::Written,0);
    let ok_archive=LinkArchiveStatus(0,0,0);
    usize index=0u64;
    while(index<archives.count){
        let archive=archive_at(archives.spans,index);
        let written=stage_input(staged,archive.archive.bytes,LinkInputKind::Archive,index);
        if(written.kind!=HostWriteKind::Written){return StagedResult(written,ok_archive,false);}
        index+=1u64;
    }
    address imports=address();
    usize objects=usize(view.object_count);
    index=0u64;
    while(index<objects){
        let encoded=encode_selected_coff(view,u64(index),address_of(imports));
        if(encoded.error!=0){
            if(encoded.bytes.data!=address()){release_host_bytes(encoded.bytes.data);}
            release_imports(imports);
            return StagedResult(ok_write,LinkArchiveStatus(0,0,encoded.error),false);
        }
        let written=stage_input(staged,HostFilePart(encoded.bytes.data,usize(encoded.bytes.length)),
            LinkInputKind::Code,index);
        if(encoded.bytes.data!=address()){release_host_bytes(encoded.bytes.data);}
        if(written.kind!=HostWriteKind::Written){
            release_imports(imports);
            return StagedResult(written,ok_archive,false);
        }
        index+=1u64;
    }
    if(imports!=address()){
        let native=write_native_archive(imports,runtime_library);
        release_imports(imports);
        if(native.coff!=0 || native.imports!=0 || native.archive!=0){
            if(native.bytes.data!=address()){release_host_bytes(native.bytes.data);}
            return StagedResult(ok_write,LinkArchiveStatus(native.archive,native.imports,native.coff),false);
        }
        if(native.bytes.data!=address()){
            let written=stage_input(staged,HostFilePart(native.bytes.data,usize(native.bytes.length)),
                LinkInputKind::Imports,0u64);
            release_host_bytes(native.bytes.data);
            if(written.kind!=HostWriteKind::Written){return StagedResult(written,ok_archive,false);}
        }
    }
    if(resources.data!=address()){
        let written=stage_input(staged,resources,LinkInputKind::Resources,0u64);
        return StagedResult(written,ok_archive,written.kind==HostWriteKind::Written);
    }
    return StagedResult(ok_write,ok_archive,true);
}

LinkResult link_selected(LinkSources sources,LinkPaths paths,LinkRequest request,read SelectView view,
    HostFilePart resources,inout BSdkInput owned_sdk,inout bool has_owned_sdk) on cpu {
    LinkResult result=link_result(LinkOutputFailure::Native);
    let nodes=allocate(max(sources.libraries.count,sources.exports.count)*size_of<BindingNode>());
    let sdk_prefix=SDK_RUNTIME_PREFIX;
    let names=select_msvc_names(sources.libraries.spans,sources.libraries.count,sources.exports.spans,
        sources.exports.count,address_of(sdk_prefix[0]),u64(SDK_RUNTIME_PREFIX_BYTES),nodes);
    free_bytes(nodes);
    UnitSpan sdk=empty_span();
    if(names.needs_sdk!=0u64){
        if(!has_owned_sdk){
            let opened=open_installed_blink_sdk();
            if(opened.missing_root!=0){return link_result(LinkOutputFailure::MissingSdkRoot);}
            if(opened.status!=0){
                result.discovery=MsvcDiscovery::System;
                result.status=opened.status;
                return result;
            }
            owned_sdk=opened.sdk;
            has_owned_sdk=true;
        }
        sdk=owned_sdk.root;
    }
    let count=sources.archives.count+usize(view.object_count)+2u64;
    let input_paths=allocate(count*size_of<UnitSpan>());
    let filename=allocate((paths.identity.length+42u64)*2u64);
    StagedInputs staged=StagedInputs(input_paths,0u64,filename,paths.directory,paths.identity);
    let prepared=stage_inputs(staged,sources.archives,view,request.runtime_library,resources);
    result.written=prepared.written;
    result.archive=prepared.archive;
    free_bytes(filename);
    bool linked=false;
    let inputs=MsvcGroup(input_paths,staged.count);
    if(prepared.complete){
        let packed=pack_arguments(paths,inputs,MsvcGroup(sources.libraries.spans,names.libraries),
            MsvcGroup(sources.exports.spans,names.exports),sdk);
        result.failure=packed.status.failure;
        result.status=packed.status.status;
        if(result.failure==MsvcFailure::None){
            result.process=run_host_process(paths.executable.data,paths.executable.length,
                packed.units.data,packed.units.length);
            free_bytes(packed.units.data);
            if(process_output_ready(result.process)){
                linked=result.process.exit_code==0;
                if(!linked){
                    if(result.process.stdout.length+result.process.stderr.length>2147483647u64){
                        result.diagnostic=HostWide(address(),0,0,i32(-1));
                    } else {
                        result.diagnostic=decode_diagnostics(result.process);
                    }
                }
            }
        }
    }
    usize at=0u64;
    while(at<staged.count){
        let path=path_at(inputs,at);
        let removed=remove_host_input(path.data,path.length);
        release_host_wide(path.data);
        if(linked && result.cleanup==0){result.cleanup=removed;}
        at+=1u64;
    }
    free_bytes(input_paths);
    if(linked && result.cleanup==0){result.output=LinkOutputFailure::None;}
    return result;
}

NativePath msvc_program_files() on cpu {
    let name=array<u16,18>(u16(80),u16(114),u16(111),u16(103),u16(114),u16(97),u16(109),u16(70),u16(105),
        u16(108),u16(101),u16(115),u16(40),u16(120),u16(56),u16(54),u16(41),u16(0));
    let key=address_of(name[0]);
    u32 capacity=GetEnvironmentVariableW(key,address(),0);
    if(capacity==0){return NativePath(address(),address(),0u64,GetLastError());}
    let heap=GetProcessHeap();
    while (true) {
        let data=HeapAlloc(heap,0,u64(capacity)*2u64);
        if (data==address()) { return NativePath(address(),address(),0u64,8); }
        SetLastError(0);
        let units=GetEnvironmentVariableW(key,data,capacity);
        let status=units==0 ? GetLastError() : 0;
        if (units<capacity && status==0) { return NativePath(data,data,u64(units),0); }
        HeapFree(heap,0,data);
        if (status!=0) { return NativePath(address(),address(),0u64,status); }
        capacity=units>capacity ? units : capacity+1;
    }
}

LinkResult link_with_resources(LinkRequest request,read SelectProduct product,bool dll,HostFilePart resources,
    inout BSdkInput owned_sdk,inout bool has_owned_sdk) on cpu {
    LinkResult result=link_result(LinkOutputFailure::Native);
    let program_files=msvc_program_files();
    if(program_files.status==203){return link_result(LinkOutputFailure::MissingProgramFiles);}
    if(program_files.status!=0){
        result.discovery=MsvcDiscovery::System;
        result.status=program_files.status;
        return result;
    }
    MsvcTools tools=discover_msvc_tools(UnitSpan(program_files.name,program_files.units));
    release_native_path(program_files);
    if(tools.failure==MsvcDiscovery::Found){
        array<u16,261> directory=array<u16,261>(u16(0));
        let units=GetTempPathW(261,address_of(directory[0]));
        if(units==0||units>=261){
            result.discovery=MsvcDiscovery::System;
            result.status=units==0 ? GetLastError() : 206;
        } else {
            let identity=temporary_identity();
            if(identity.status!=0){
                result.discovery=MsvcDiscovery::System;
                result.status=identity.status;
            } else {
                LinkSources sources=link_sources(product.view,request.handles);
                let paths=LinkPaths(UnitSpan(address_of(directory[0]),u64(units)),tools.paths[0],request.path,
                    MsvcGroup(address_of(tools.paths[1]),3u64),UnitSpan(address_of(identity.units[0]),32u64),
                    dll ? 0u64 : product.result.plan.stack_reserve,u32(dll));
                result=link_selected(sources,paths,request,product.view,resources,owned_sdk,has_owned_sdk);
                free_bytes(sources.archives.spans);
                free_bytes(sources.libraries.spans);
                free_bytes(sources.exports.spans);
            }
        }
    } else {
        result.discovery=tools.failure;
        result.status=tools.status;
        result.process=tools.output;
    }
    for(index in 0..4){
        if(tools.paths[index].data!=address()){release_host_wide(tools.paths[index].data);}
    }
    return result;
}

LinkResult link_msvc(LinkRequest request,read SelectProduct product,bool dll,
    inout BSdkInput owned_sdk,inout bool has_owned_sdk) on cpu {
    usize objects=usize(product.view.object_count);
    address modules=address();
    u64 module_count=0u64;
    usize index=0u64;
    while(index<objects){
        let row=select_object_at(product.view,index);
        if(row.keep_archive!=0u64){
            let st=unsafe_position<ObjectStore>(source_handle_at(request.handles,row.source));
            if(st.has_archive!=0 && st.has_resource!=0){
                if(module_count==0u64){modules=allocate(objects*size_of<ResourceModule>());}
                unsafe_position<ResourceModule>(advance(modules,usize(module_count)*size_of<ResourceModule>()))=
                    ResourceModule(st.res_prefix,st.res_abi,u64(st.res_types),u64(st.res_programs));
                module_count+=1u64;
            }
        }
        index+=1u64;
    }
    let object=encode_object(modules,module_count);
    free_bytes(modules);
    if(object.issue.error!=0u64 || object.coff!=0){
        LinkResult result=link_result(LinkOutputFailure::Native);
        result.resources=object.issue;
        result.archive.coff=object.coff;
        return result;
    }
    let result=link_with_resources(request,product,dll,HostFilePart(object.bytes.bytes,object.bytes.length),
        owned_sdk,has_owned_sdk);
    release_object(object.bytes.bytes);
    return result;
}

HostWriteResult write_link_companion(UnitSpan target, UnitSpan extension, MetadataBytes content) on cpu {
    ExtensionPlan plan = extension_prepare(target, extension.length);
    handle heap = GetProcessHeap();
    address path = HeapAlloc(heap, 0, (plan.length + 1u64) * 2u64);
    if (address_bits(path) == 0u64) {
        return HostWriteResult(HostWriteKind::OpenError, u32(ERROR_NOT_ENOUGH_MEMORY));
    }
    extension_encode(target, extension, plan, path);
    unsafe_position<u16>(unsafe_address(address_bits(path) + plan.length * 2u64)) = u16(0);
    HostWriteResult written = write_host_output(path, plan.length, content.bytes, content.length);
    HeapFree(heap, 0, path);
    return written;
}

HostWriteResult write_link_bindings(UnitSpan path, LinkBindings bindings, MetadataBytes library) on cpu {
    let header = array<u16,5>(u16(97), u16(98), u16(105), u16(46), u16(104));
    HostWriteResult written = write_link_companion(path, UnitSpan(address_of(header[0]), 5u64), bindings.header);
    if (written.kind != HostWriteKind::Written) { return written; }

    MetadataBytes binding = bindings.rust;
    usize size = rust_link_binding(binding, bindings.prefix, library, address());
    address rendered = address();
    handle heap = GetProcessHeap();
    if (size != 0u64) {
        rendered = HeapAlloc(heap, 0, size);
        if (address_bits(rendered) == 0u64) {
            return HostWriteResult(HostWriteKind::OpenError, u32(ERROR_NOT_ENOUGH_MEMORY));
        }
        usize bytes = rust_link_binding(binding, bindings.prefix, library, rendered);
        binding = MetadataBytes(rendered, bytes);
    }
    let rust = array<u16,2>(u16(114), u16(115));
    written = write_link_companion(path, UnitSpan(address_of(rust[0]), 2u64), binding);
    if (address_bits(rendered) != 0u64) { HeapFree(heap, 0, rendered); }
    return written;
}

LinkBindings entry_bindings(SelectView view,address handles) on cpu {
    let empty=MetadataBytes(address(),0u64);
    if(view.object_count==0u64){return LinkBindings(empty,empty,empty);}
    let row=select_object_at(view,0u64);
    let st=unsafe_position<ObjectStore>(source_handle_at(handles,row.source));
    if(st.kind!=1){return LinkBindings(empty,empty,empty);}
    return LinkBindings(
        MetadataBytes(st.header.bytes,usize(st.header.length)),
        MetadataBytes(st.binding.bytes,usize(st.binding.length)),
        MetadataBytes(st.prefix.bytes,usize(st.prefix.length))
    );
}

LinkResult link_dll(LinkRequest request,read SelectProduct product,
    inout BSdkInput owned_sdk,inout bool has_owned_sdk) on cpu {
    UnitSpan stem=file_stem(request.path);
    if(stem.length==0u64){return link_result(LinkOutputFailure::LibraryName);}
    i32 size=WideCharToMultiByte(UTF8,REJECT_INVALID_UTF16,stem.data,i32(stem.length),
        address(),i32(0),address(),address());
    if(size==i32(0)){return link_result(LinkOutputFailure::LibraryName);}
    handle heap=GetProcessHeap();
    address bytes=HeapAlloc(heap,0,usize(size));
    if(bytes==address()){
        LinkResult result=link_result(LinkOutputFailure::None);
        result.written=HostWriteResult(HostWriteKind::OpenError,ERROR_NOT_ENOUGH_MEMORY);
        return result;
    }
    i32 written=WideCharToMultiByte(UTF8,REJECT_INVALID_UTF16,stem.data,i32(stem.length),
        bytes,size,address(),address());
    LinkResult result=link_result(LinkOutputFailure::LibraryName);
    if(written!=i32(0)){
        result=link_msvc(request,product,true,owned_sdk,has_owned_sdk);
        if(result.output==LinkOutputFailure::None){
            result.written=write_link_bindings(request.path,
                entry_bindings(product.view,request.handles),MetadataBytes(bytes,usize(written)));
        }
    }
    HeapFree(heap,0,bytes);
    return result;
}

bool has_runtime_marker(ObjectStore st,BindingBytes marker) on cpu {
    if(st.has_archive==0){return false;}
    usize slot=0u64;
    while(slot<usize(st.libraries.count)){
        let lib=unsafe_position<BindingBytes>(advance(st.libraries.data,slot*size_of<BindingBytes>()));
        if(bytes_compare(lib,marker)==i32(0)){return true;}
        slot+=1u64;
    }
    return false;
}

LinkResult expand_runtime_libraries(read SelectView view,address handles,
    inout BSdkInput owned_sdk,inout bool has_owned_sdk) on cpu {
    array<u8,8> marker_bytes="BRuntime";
    let marker=BindingBytes(address_of(marker_bytes[0]),8u64);
    RuntimeLibraries list=RuntimeLibraries(empty_rows(),address(),PluginInputIssue(0,0));
    bool has_list=false;
    usize objects=usize(view.object_count);
    usize index=0u64;
    while(index<objects){
        let row=select_object_at(view,index);
        if(row.keep_archive!=0u64){
            let handle=source_handle_at(handles,row.source);
            let st=unsafe_position<ObjectStore>(handle);
            if(has_runtime_marker(st,marker)){
                if(!has_list){
                    let opened=open_installed_blink_sdk();
                    if(opened.missing_root!=0){return link_result(LinkOutputFailure::MissingSdkRoot);}
                    if(opened.status!=0){
                        LinkResult result=link_result(LinkOutputFailure::Native);
                        result.discovery=MsvcDiscovery::System;
                        result.status=opened.status;
                        return result;
                    }
                    owned_sdk=opened.sdk;
                    has_owned_sdk=true;
                    list=collect_runtime_libraries(owned_sdk.root);
                    if(list.issue.kind!=0){
                        let path=join_tool_literal(owned_sdk.root,"Plugins/runtime/BRuntime/BRuntime.blplugin");
                        LinkResult result=link_result(LinkOutputFailure::Native);
                        result.plugin_issue=list.issue;
                        result.diagnostic=HostWide(path.data,0,u32(path.length),i32(0));
                        release_runtime_libraries(list);
                        return result;
                    }
                    has_list=true;
                }
                object_store_expand_runtime_libs(handle,marker,list.rows.data,list.rows.count);
            }
        }
        index+=1u64;
    }
    if(has_list){release_runtime_libraries(list);}
    return link_result(LinkOutputFailure::None);
}

LinkResult link_pe(LinkRequest request,read SelectProduct product) on cpu {
    let projection=project_selection(product);
    if(projection.storage==address() && product.view.object_count!=0u64){
        LinkResult result=link_result(LinkOutputFailure::Native);
        result.combine=CombineIssue(7u64,CombineName(address(),0u64));
        return result;
    }
    let pe=link_objects(projection.source,product.result.plan.stack_reserve);
    release(projection.storage);
    if(pe.issue.error!=0u64 || pe.written.error!=0u64 || pe.written.status!=0){
        if(pe.written.bytes.data!=address()){release_host_bytes(pe.written.bytes.data);}
        LinkResult result=link_result(LinkOutputFailure::Native);
        result.combine=pe.issue;
        result.pe_error=pe.written.error;
        result.reloc_status=pe.written.status;
        result.reloc_kind=pe.written.kind;
        return result;
    }
    LinkResult result=link_result(LinkOutputFailure::None);
    result.written=write_host_output(request.path.data,request.path.length,
        pe.written.bytes.data,usize(pe.written.bytes.length));
    if(pe.written.bytes.data!=address()){release_host_bytes(pe.written.bytes.data);}
    return result;
}

extern "C" LinkResult deliver_link_output(LinkRequest request,address product_handle) on cpu {
    SelectProduct product=unsafe_position<SelectProduct>(product_handle);
    BSdkInput owned_sdk=BSdkInput(empty_span(),unsafe_handle(0u64));
    bool has_owned_sdk=false;
    LinkResult expanded=expand_runtime_libraries(product.view,request.handles,owned_sdk,has_owned_sdk);
    if(expanded.output!=LinkOutputFailure::None || expanded.plugin_issue.kind!=0){
        if(has_owned_sdk){release_installed_blink_sdk(owned_sdk);}
        return expanded;
    }
    u32 directory=create_output_directories(request.parent.data,request.parent.length);
    if(directory!=0){
        if(has_owned_sdk){release_installed_blink_sdk(owned_sdk);}
        LinkResult result=link_result(LinkOutputFailure::None);
        result.written=HostWriteResult(HostWriteKind::OpenError,directory);
        return result;
    }
    LinkResult result=link_result(LinkOutputFailure::NoProduct);
    if(product.result.plan.product==EntryProduct::Pe){
        result=link_pe(request,product);
    } else if(product.result.plan.product==EntryProduct::HostApplication){
        result=link_msvc(request,product,false,owned_sdk,has_owned_sdk);
    } else if(product.result.plan.product==EntryProduct::Dll){
        result=link_dll(request,product,owned_sdk,has_owned_sdk);
    } else if(product.result.plan.product==EntryProduct::DllWithoutArchive){
        result=link_result(LinkOutputFailure::MissingArchive);
    }
    if(has_owned_sdk){release_installed_blink_sdk(owned_sdk);}
    return result;
}
