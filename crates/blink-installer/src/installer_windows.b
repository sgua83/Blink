module installer_windows;
import blink.windows.error;
import blink.windows.path_core;
import blink.windows.process;
import blink.windows.system;
import bootstrap.ast_storage;
import bootstrap.host_file;
import bootstrap.host_sdk;
import installer_payload;

extern "C" i32 OpenProcessToken(handle process,u32 access,write handle token) on cpu
    ensures initialized(token,returned!=0) from "ADVAPI32.dll";
extern "C" i32 GetTokenInformation(handle token,u32 information,address data,u32 length,write u32 written) on cpu
    ensures initialized(written,returned!=0) from "ADVAPI32.dll";
extern "C" i32 RegOpenKeyExW(handle key,address name,u32 options,u32 access,write handle result) on cpu
    ensures initialized(result,returned==0) from "ADVAPI32.dll";
extern "C" i32 RegQueryValueExW(handle key,address name,address reserved,inout u32 kind,address data,inout u32 bytes) on cpu
    from "ADVAPI32.dll";
extern "C" i32 RegSetValueExW(handle key,address name,u32 reserved,u32 kind,address data,u32 bytes) on cpu
    from "ADVAPI32.dll";
extern "C" i32 RegCloseKey(handle key) on cpu from "ADVAPI32.dll";
extern "C" i64 ShellExecuteW(handle window,address verb,address executable,address parameters,address directory,i32 show) on cpu
    from "SHELL32.dll";
extern "C" i32 MessageBoxW(handle window,address text,address title,u32 flags) on cpu from "USER32.dll";
extern "C" i64 SendMessageTimeoutW(handle window,u32 message,u64 wparam,address lparam,u32 mode,u32 timeout,write u64 result) on cpu
    ensures initialized(result,returned!=0) from "USER32.dll";
extern "C" i32 ReplaceFileW(address replaced,address replacement,address backup,u32 flags,address excluded,address reserved) on cpu
    from "KERNEL32.dll";
extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,u64 length) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap,u32 flags,address data,u64 length) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";
extern "C" void RtlMoveMemory(address output,address input,u64 size) on cpu from "KERNEL32.dll";

InstallerStatus ok() on cpu { return InstallerStatus(InstallerError::None,0); }
InstallerStatus system_error(u32 code) on cpu { return InstallerStatus(InstallerError::System,code); }

extern "C" InstallerElevation installer_elevation() on cpu {
    handle token=handle();
    if (OpenProcessToken(GetCurrentProcess(),8,token)==0) {
        return InstallerElevation(system_error(GetLastError()),0);
    }
    u32 elevated=0;
    u32 written=0;
    i32 queried=GetTokenInformation(token,20,address_of(elevated),4,written);
    u32 error=queried==0 ? GetLastError() : 0;
    i32 closed=CloseHandle(token);
    if (queried==0) { return InstallerElevation(system_error(error),0); }
    if (closed==0) { return InstallerElevation(system_error(GetLastError()),0); }
    return InstallerElevation(ok(),elevated);
}

extern "C" InstallerStatus installer_elevate(address executable) on cpu {
    array<u16,6> verb=array<u16,6>(u16(114),u16(117),u16(110),u16(97),u16(115),u16(0));
    i64 result=ShellExecuteW(handle(),address_of(verb),executable,address(),address(),i32(1));
    return result<=i64(32) ? InstallerStatus(InstallerError::Elevation,u32(result)) : ok();
}

extern "C" void installer_message(address text,u32 failed) on cpu {
    array<u16,9> title=array<u16,9>(u16(66),u16(108),u16(105),u16(110),u16(107),u16(32),u16(0x5b89),u16(0x88c5),u16(0));
    MessageBoxW(handle(),text,address_of(title),failed!=0 ? 16 : 64);
}

extern "C" InstallerStatus installer_replace(address candidate,address destination) on cpu {
    if (ReplaceFileW(destination,candidate,address(),0,address(),address())==0) { return system_error(GetLastError()); }
    return ok();
}

InstallerStatus notify_environment(handle target) on cpu {
    array<u16,12> environment=array<u16,12>(u16(69),u16(110),u16(118),u16(105),u16(114),u16(111),
        u16(110),u16(109),u16(101),u16(110),u16(116),u16(0));
    u64 receipt=0u64;
    i64 notified=SendMessageTimeoutW(target,0x1a,0u64,address_of(environment),2,5000,receipt);
    return notified==0 ? system_error(GetLastError()) : ok();
}

extern "C" InstallerStatus installer_refresh_environment() on cpu {
    return notify_environment(unsafe_handle(65535u64));
}

address units_at(address data,u64 index) on cpu { return unsafe_address(address_bits(data)+index*2u64); }
u16 unit_at(address data,u64 index) on cpu { return unsafe_position<u16>(units_at(data,index)); }
void put_unit(address data,u64 index,u16 value) on cpu { unsafe_position<u16>(units_at(data,index))=value; }

bool valid_utf16(UnitSpan units) on cpu {
    u64 index=0u64;
    while (index<units.length) {
        u16 first=unit_at(units.data,index);
        index+=1u64;
        if (first<u16(0xd800) || first>u16(0xdfff)) { continue; }
        if (first>u16(0xdbff) || index==units.length) { return false; }
        u16 second=unit_at(units.data,index);
        if (second<u16(0xdc00) || second>u16(0xdfff)) { return false; }
        index+=1u64;
    }
    return true;
}

u16 ascii_lower(u16 unit) on cpu {
    return unit>=u16(65) && unit<=u16(90) ? u16(u32(unit)+32) : unit;
}

bool same_path(UnitSpan text,u64 start,u64 end,UnitSpan binary) on cpu {
    if (end-start!=binary.length) { return false; }
    u64 index=0u64;
    while (index<binary.length) {
        if (ascii_lower(unit_at(text.data,start+index))!=ascii_lower(unit_at(binary.data,index))) { return false; }
        index+=1u64;
    }
    return true;
}

u64 end_of_part(UnitSpan text,u64 start) on cpu {
    u64 end=start;
    while (end<text.length && unit_at(text.data,end)!=u16(59)) { end+=1u64; }
    return end;
}

u64 remove_blink_paths(UnitSpan text,UnitSpan binary) on cpu {
    u64 written=0u64;
    u64 start=0u64;
    bool first=true;
    while (true) {
        u64 end=end_of_part(text,start);
        if (!same_path(text,start,end,binary)) {
            if (!first) { put_unit(text.data,written,u16(59)); written+=1u64; }
            if (end!=start && written!=start) { RtlMoveMemory(units_at(text.data,written),units_at(text.data,start),(end-start)*2u64); }
            written+=end-start;
            first=false;
        }
        if (end==text.length) { break; }
        start=end+1u64;
    }
    return written;
}

InstallerStatus configure_path_key(handle key,UnitSpan binary) on cpu {
    array<u16,5> name=array<u16,5>(u16(80),u16(97),u16(116),u16(104),u16(0));
    u32 kind=0;
    u32 bytes=0;
    i32 status=RegQueryValueExW(key,address_of(name),address(),kind,address(),bytes);
    if (status!=0) { return system_error(u32(status)); }
    handle heap=GetProcessHeap();
    u64 capacity=(u64(bytes)+1u64)&0xfffffffffffffffeu64;
    address buffer=HeapAlloc(heap,0,capacity);
    if (buffer==address()) { return system_error(8); }
    status=RegQueryValueExW(key,address_of(name),address(),kind,buffer,bytes);
    if (status!=0) { HeapFree(heap,0,buffer); return system_error(u32(status)); }
    if (kind!=1 && kind!=2) {
        HeapFree(heap,0,buffer);
        return InstallerStatus(InstallerError::RegistryValueType,0);
    }
    u64 units=u64(bytes)/2u64;
    if (units!=0u64 && unit_at(buffer,units-1u64)==u16(0)) { units-=1u64; }
    UnitSpan text=UnitSpan(buffer,units);
    if (!valid_utf16(text)) { HeapFree(heap,0,buffer); return InstallerStatus(InstallerError::RegistryText,0); }
    if (!valid_utf16(binary)) { HeapFree(heap,0,buffer); return InstallerStatus(InstallerError::InstallPath,0); }
    if (same_path(text,0u64,end_of_part(text,0u64),binary)) { HeapFree(heap,0,buffer); return ok(); }

    u64 kept=remove_blink_paths(text,binary);
    u64 total=binary.length+1u64+kept+1u64;
    if (total>2147483647u64) { HeapFree(heap,0,buffer); return InstallerStatus(InstallerError::PathLength,0); }
    if (total*2u64>capacity) {
        address grown=HeapReAlloc(heap,0,buffer,total*2u64);
        if (grown==address()) { HeapFree(heap,0,buffer); return system_error(8); }
        buffer=grown;
    }
    if (kept!=0u64) { RtlMoveMemory(units_at(buffer,binary.length+1u64),buffer,kept*2u64); }
    if (binary.length!=0u64) { RtlMoveMemory(buffer,binary.data,binary.length*2u64); }
    put_unit(buffer,binary.length,u16(59));
    put_unit(buffer,total-1u64,u16(0));
    status=RegSetValueExW(key,address_of(name),0,kind,buffer,u32(total*2u64));
    HeapFree(heap,0,buffer);
    return status==0 ? ok() : system_error(u32(status));
}

extern "C" InstallerStatus installer_configure_path(address binary,u64 units) on cpu {
    array<u16,61> key_name=array<u16,61>(
        u16(83),u16(89),u16(83),u16(84),u16(69),u16(77),u16(92),
        u16(67),u16(117),u16(114),u16(114),u16(101),u16(110),u16(116),u16(67),u16(111),u16(110),u16(116),u16(114),u16(111),u16(108),u16(83),u16(101),u16(116),u16(92),
        u16(67),u16(111),u16(110),u16(116),u16(114),u16(111),u16(108),u16(92),
        u16(83),u16(101),u16(115),u16(115),u16(105),u16(111),u16(110),u16(32),u16(77),u16(97),u16(110),u16(97),u16(103),u16(101),u16(114),u16(92),
        u16(69),u16(110),u16(118),u16(105),u16(114),u16(111),u16(110),u16(109),u16(101),u16(110),u16(116),u16(0));
    handle key=handle();
    i32 opened=RegOpenKeyExW(unsafe_handle(0xffffffff80000002u64),address_of(key_name),0,3,key);
    if (opened!=0) { return system_error(u32(opened)); }
    InstallerStatus result=configure_path_key(key,UnitSpan(binary,units));
    i32 closed=RegCloseKey(key);
    if (result.error!=InstallerError::None) { return result; }
    return closed==0 ? result : system_error(u32(closed));
}

VersionOutput failed_version(VersionError error,u32 code) on cpu {
    return VersionOutput(PayloadBytes(address(),0u64),error,code);
}

extern "C" void release_version_output(PayloadBytes output) on cpu {
    if (output.data!=address()) { release_source(output.data); }
}

bool matches_version(PayloadBytes text,PayloadBytes expected) on cpu {
    if (text.length<expected.length) { return false; }
    u64 end=text.length-expected.length;
    u64 index=0u64;
    while (index<expected.length) {
        u8 report=unsafe_position<u8>(unsafe_address(address_bits(text.data)+end+index));
        u8 wanted=unsafe_position<u8>(unsafe_address(address_bits(expected.data)+index));
        if (report!=wanted) { return false; }
        index+=1u64;
    }
    return true;
}

extern "C" VersionOutput installer_check_version(address tool,u64 units,PayloadBytes expected) on cpu {
    let arguments=array<u16,10>(u16(45),u16(45),u16(118),u16(101),u16(114),u16(115),u16(105),u16(111),u16(110),u16(0));
    HostProcessOutput captured=capture_host_process(tool,units,address_of(arguments[0]),10u64,CREATE_NO_WINDOW);
    if (captured.stderr.data!=address()) { release_source(captured.stderr.data); }
    PayloadBytes output=PayloadBytes(captured.stdout.data,captured.stdout.length);
    if (captured.status!=0) {
        release_version_output(output);
        return failed_version(VersionError::Process,captured.status);
    }
    StorageError capture_error=captured.stdout.error.kind!=0 ? captured.stdout.error : captured.stderr.error;
    if (capture_error.kind!=0) {
        release_version_output(output);
        return failed_version(VersionError::Output,capture_error.native_code);
    }
    VersionText report=read_version_text(output);
    if (!report.valid) {
        release_version_output(output);
        return failed_version(VersionError::Text,0);
    }
    if (captured.exit_code!=0 || !matches_version(report.bytes,expected)) {
        release_version_output(output);
        return failed_version(VersionError::Version,0);
    }
    return VersionOutput(output,VersionError::None,0);
}

extern "C" i32 GetConsoleMode(handle stream,write u32 mode) on cpu
    ensures initialized(mode,returned!=0) from "KERNEL32.dll";
extern "C" i32 WriteConsoleW(handle stream,address units,u32 count,write u32 written,address reserved) on cpu
    ensures initialized(written,returned!=0) from "KERNEL32.dll";
extern "C" i32 MultiByteToWideChar(u32 page,u32 flags,address input,i32 bytes,address output,i32 capacity) on cpu
    from "KERNEL32.dll";

extern "C" void installer_write_text(handle stream,PayloadBytes text) on cpu {
    u32 mode=0;
    if (GetConsoleMode(stream,mode)==i32(0)) {
        write_host_bytes(stream,text.data,text.length);
        return;
    }
    array<u16,512> units=array<u16,512>(u16(0));
    u64 first=0u64;
    while (first<text.length) {
        u64 remaining=text.length-first;
        u64 last=first+(remaining>512u64 ? 512u64 : remaining);
        // Keep a UTF-8 character whole when crossing a conversion buffer.
        if (last<text.length) {
            while ((u32(unsafe_position<u8>(unsafe_address(address_bits(text.data)+last)))&0xc0)==0x80) { last-=1u64; }
        }
        address input=unsafe_address(address_bits(text.data)+first);
        address output=address_of(units[0]);
        i32 count=MultiByteToWideChar(65001,8,input,i32(last-first),output,i32(512));
        if (count==i32(0)) { return; }
        u32 offset=0;
        while (offset<u32(count)) {
            u32 written=0;
            if (WriteConsoleW(stream,unsafe_address(address_bits(output)+u64(offset)*2u64),
                    u32(count)-offset,written,address())==i32(0) || written==0) { return; }
            offset+=written;
        }
        first=last;
    }
}
