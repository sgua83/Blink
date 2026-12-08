module installer_files;
import blink.windows.directory;
import blink.windows.error;
import blink.windows.file_native;
import blink.windows.system;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,u64 length) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap,u32 flags,address data,u64 length) on cpu from "KERNEL32.dll";
extern "C" void RtlMoveMemory(address output,address input,u64 length) on cpu from "KERNEL32.dll";
extern "C" u32 GetModuleFileNameW(handle module_handle,address output,u32 capacity) on cpu from "KERNEL32.dll";
extern "C" i32 WideCharToMultiByte(u32 code_page,u32 flags,address units,i32 count,address bytes,i32 capacity,
    address substitute,address used_substitute) on cpu from "KERNEL32.dll";
extern "C" i32 FlushFileBuffers(handle file) on cpu from "KERNEL32.dll";

struct Files { address entries; u32 length; u32 capacity; };

address after(address data,u64 bytes) on cpu { return unsafe_address(address_bits(data)+bytes); }
void free_bytes(address data) on cpu { release_payload(PayloadBytes(data,0u64)); }

u16 path_unit(UnitSpan path,u64 at) on cpu { return unsafe_position<u16>(after(path.data,at*2u64)); }

UnitSpan join_units(UnitSpan base,UnitSpan tail) on cpu {
    u64 separator=0u64;
    if (base.length!=0u64 && tail.length!=0u64) {
        u16 last=path_unit(base,base.length-1u64);
        if (last!=u16(92) && last!=u16(47)) { separator=1u64; }
    }
    u64 total=base.length+separator+tail.length;
    address path=HeapAlloc(GetProcessHeap(),0,(total+1u64)*2u64);
    if (path==address()) { return UnitSpan(address(),0u64); }
    if (base.length!=0u64) { RtlMoveMemory(path,base.data,base.length*2u64); }
    if (separator!=0u64) { unsafe_position<u16>(after(path,base.length*2u64))=u16(92); }
    if (tail.length!=0u64) { RtlMoveMemory(after(path,(base.length+separator)*2u64),tail.data,tail.length*2u64); }
    unsafe_position<u16>(after(path,total*2u64))=u16(0);
    return UnitSpan(path,total);
}

extern "C" UnitSpan package_module_name() on cpu {
    address path=HeapAlloc(GetProcessHeap(),0,65536u64);
    if (path==address()) { return UnitSpan(address(),0u64); }
    u32 size=GetModuleFileNameW(handle(),path,32768);
    if (size==0 || size>=32768) { free_bytes(path); return UnitSpan(address(),0u64); }
    return UnitSpan(path,u64(size));
}

extern "C" PayloadBytes package_path_text(UnitSpan name) on cpu {
    i32 size=WideCharToMultiByte(65001,128,name.data,i32(name.length),address(),i32(0),address(),address());
    if (size==0) { return PayloadBytes(address(),0u64); }
    address bytes=HeapAlloc(GetProcessHeap(),0,u64(size));
    if (bytes==address()) { return PayloadBytes(address(),0u64); }
    i32 written=WideCharToMultiByte(65001,128,name.data,i32(name.length),bytes,size,address(),address());
    if (written!=size) { free_bytes(bytes); return PayloadBytes(address(),0u64); }
    return PayloadBytes(bytes,u64(size));
}

address file_slot(Files files,u32 index) on cpu {
    return after(files.entries,u64(index)*size_of<PayloadFile>());
}

bool reserve_files(inout Files files) on cpu {
    if (files.length<files.capacity) { return true; }
    if (files.capacity==4294967295) { return false; }
    u32 capacity=files.capacity>2147483647 ? 4294967295 : files.capacity*2;
    if (capacity==0) { capacity=32; }
    handle heap=GetProcessHeap();
    u64 bytes=u64(capacity)*size_of<PayloadFile>();
    address entries=files.entries==address() ? HeapAlloc(heap,0,bytes) : HeapReAlloc(heap,0,files.entries,bytes);
    if (entries==address()) { return false; }
    files.entries=entries;
    files.capacity=capacity;
    return true;
}

u32 add_file(UnitSpan root,UnitSpan relative,inout Files files) on cpu {
    PayloadBytes name=package_path_text(relative);
    if (name.data==address()) { return 1113; }
    u64 index=0u64;
    while (index<name.length) {
        address byte=after(name.data,index);
        if (unsafe_position<u8>(byte)==u8(92)) { unsafe_position<u8>(byte)=u8(47); }
        index+=1u64;
    }
    UnitSpan path=join_units(root,relative);
    if (path.data==address() || !reserve_files(files)) {
        free_bytes(path.data);
        release_payload(name);
        return 8;
    }
    unsafe_position<PayloadFile>(file_slot(files,files.length))=PayloadFile(name,path.data,path.length);
    files.length+=1;
    return 0;
}

void drop_files(Files files) on cpu {
    u32 index=0;
    while (index<files.length) {
        PayloadFile file=unsafe_position<PayloadFile>(file_slot(files,index));
        release_payload(file.name);
        free_bytes(file.path);
        index+=1;
    }
    free_bytes(files.entries);
}

UnitSpan found_name(address data) on cpu {
    address name=address_of(unsafe_position<FindData>(data).name[0]);
    UnitSpan path=UnitSpan(name,0u64);
    while (path.length<260u64 && path_unit(path,path.length)!=u16(0)) { path.length+=1u64; }
    return path;
}

bool dot_path(UnitSpan name) on cpu {
    return name.length!=0u64 && name.length<=2u64 && path_unit(name,0u64)==u16(46) &&
        (name.length==1u64 || path_unit(name,1u64)==u16(46));
}

u32 read_directory(UnitSpan root,UnitSpan relative,inout Files files) on cpu {
    UnitSpan directory=join_units(root,relative);
    if (directory.data==address()) { return 8; }
    u16 star=u16(42);
    UnitSpan pattern=join_units(directory,UnitSpan(address_of(star),1u64));
    free_bytes(directory.data);
    if (pattern.data==address()) { return 8; }
    NativePath search=native_path(pattern.data,pattern.length,true);
    if (search.status!=0) { free_bytes(pattern.data); return search.status; }
    address found=HeapAlloc(GetProcessHeap(),8,size_of<FindData>());
    if (found==address()) { release_native_path(search); free_bytes(pattern.data); return 8; }
    handle cursor=FindFirstFileW(search.name,unsafe_position<FindData>(found));
    u32 error=cursor==INVALID_HANDLE_VALUE ? GetLastError() : 0;
    release_native_path(search);
    free_bytes(pattern.data);
    if (cursor==INVALID_HANDLE_VALUE) { free_bytes(found); return error==2 ? 0 : error; }
    while (true) {
        UnitSpan name=found_name(found);
        if (!dot_path(name)) {
            u32 flags=unsafe_position<FindData>(found).attributes;
            u32 tag=unsafe_position<FindData>(found).reserved0;
            if ((flags&1024)!=0 && (tag&0x20000000)!=0) { error=50; break; }
            UnitSpan child=join_units(relative,name);
            if (child.data==address()) { error=8; break; }
            error=(flags&16)!=0 ? read_directory(root,child,files) : add_file(root,child,files);
            free_bytes(child.data);
            if (error!=0) { break; }
        }
        if (FindNextFileW(cursor,unsafe_position<FindData>(found))==0) {
            error=GetLastError();
            if (error==18) { error=0; }
            break;
        }
    }
    i32 closed=FindClose(cursor);
    if (error==0 && closed==0) { error=GetLastError(); }
    free_bytes(found);
    return error;
}

i32 compare_names(PayloadBytes left,PayloadBytes right) on cpu {
    u64 index=0u64;
    while (index<left.length && index<right.length) {
        u8 a=unsafe_position<u8>(after(left.data,index));
        u8 b=unsafe_position<u8>(after(right.data,index));
        if (a!=b) {
            if (a==u8(47)) { return i32(-1); }
            if (b==u8(47)) { return i32(1); }
            return a<b ? i32(-1) : i32(1);
        }
        index+=1u64;
    }
    return i32(left.length>right.length)-i32(left.length<right.length);
}

void sift(Files files,u32 parent,u32 length) on cpu {
    u32 root=parent;
    PayloadFile value=unsafe_position<PayloadFile>(file_slot(files,root));
    while (root<length/2) {
        u32 child=root*2+1;
        PayloadFile selected=unsafe_position<PayloadFile>(file_slot(files,child));
        if (child+1<length) {
            PayloadFile right=unsafe_position<PayloadFile>(file_slot(files,child+1));
            if (compare_names(selected.name,right.name)<0) { child+=1; selected=right; }
        }
        if (compare_names(value.name,selected.name)>=0) { break; }
        unsafe_position<PayloadFile>(file_slot(files,root))=selected;
        root=child;
    }
    unsafe_position<PayloadFile>(file_slot(files,root))=value;
}

void sort_files(Files files) on cpu {
    u32 index=files.length/2;
    while (index!=0) { index-=1; sift(files,index,files.length); }
    u32 length=files.length;
    while (length>1) {
        length-=1;
        address start=file_slot(files,0);
        address end=file_slot(files,length);
        PayloadFile first=unsafe_position<PayloadFile>(start);
        unsafe_position<PayloadFile>(start)=unsafe_position<PayloadFile>(end);
        unsafe_position<PayloadFile>(end)=first;
        sift(files,0,length);
    }
}

u32 write_package(address name,u64 units,PayloadBytes bytes) on cpu {
    NativePath path=native_path(name,units,true);
    if (path.status!=0) { return path.status; }
    handle output=CreateFileW(path.name,0x40000000,7,address(),2,0x80,handle());
    u32 error=output==INVALID_HANDLE_VALUE ? GetLastError() : 0;
    release_native_path(path);
    if (output==INVALID_HANDLE_VALUE) { return error; }
    u64 offset=0u64;
    while (offset<bytes.length) {
        u64 remaining=bytes.length-offset;
        u32 count=remaining>65536u64 ? 65536 : u32(remaining);
        u32 written=0;
        if (WriteFile(output,after(bytes.data,offset),count,written,address())==0) { error=GetLastError(); break; }
        if (written==0) { error=29; break; }
        offset+=u64(written);
    }
    if (error==0 && FlushFileBuffers(output)==0) { error=GetLastError(); }
    i32 closed=CloseHandle(output);
    if (error==0 && closed==0) { error=GetLastError(); }
    return error;
}

extern "C" PackResult pack_directory(UnitSpan root,address output,u64 output_units) on cpu {
    if (root.length==0u64 || output_units==0u64) { return PackResult(123,0,0u64); }
    Files files=Files(address(),0,0);
    u32 status=read_directory(root,UnitSpan(address(),0u64),files);
    if (status!=0) { drop_files(files); return PackResult(status,0,0u64); }
    sort_files(files);
    UnitSpan executable=package_module_name();
    if (executable.data==address()) { drop_files(files); return PackResult(2,0,0u64); }
    PayloadBuffer stub=read_installer_file(executable.data,executable.length);
    free_bytes(executable.data);
    if (stub.error!=PayloadError::None) { drop_files(files); return PackResult(13,0,0u64); }
    PayloadBuffer packed=pack_files(stub.bytes,files.entries,files.length);
    release_payload(stub.bytes);
    drop_files(files);
    if (packed.error!=PayloadError::None) { return PackResult(packed.os_error==0 ? 13 : packed.os_error,0,0u64); }
    status=write_package(output,output_units,packed.bytes);
    release_payload(packed.bytes);
    return PackResult(status,files.length,packed.bytes.length);
}
