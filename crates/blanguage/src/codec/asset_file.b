module codec.asset_file;
import blink.windows.file;
import blink.windows.path_core;
import blink.windows.system;
import blink.windows.error;

const u64 AssetOutputCapacity=8192u64;
const u32 FileTypeDisk=1;
const u32 BrokenPipe=109;
const u32 AlreadyExists=183;
const i32 FileAllocationInfo=i32(5);
const i32 FileEndOfFileInfo=i32(6);

extern "C" u32 GetFileType(handle file) on cpu from "KERNEL32.dll";
extern "C" i32 GetFileSizeEx(handle file, write i64 bytes) on cpu from "KERNEL32.dll";
extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap, u32 flags, usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap, u32 flags, address data) on cpu from "KERNEL32.dll";
extern "C" address memcpy(address target, address source, usize bytes) on cpu from "ucrtbase.dll";

address asset_offset(address base, u64 offset) on cpu {
    return unsafe_address(address_bits(base)+offset);
}

AssetFile asset_open_error(AssetFailureKind kind, u32 code) on cpu {
    return AssetFile(INVALID_HANDLE_VALUE,address(),0u64,AssetFailure(kind,code));
}

u32 asset_truncate(handle file) on cpu {
    let empty=i64(0);
    if (SetFileInformationByHandle(file,FileAllocationInfo,address_of(empty),8)!=i32(0)) { return 0; }
    if (SetFileInformationByHandle(file,FileEndOfFileInfo,address_of(empty),8)!=i32(0)) { return 0; }
    return GetLastError();
}

extern "C" AssetFile open_asset_file(address path, usize units, u32 writing) on cpu {
    usize position=0u64;
    while (position<units) {
        if (unsafe_position<u16>(asset_offset(path,position*size_of<u16>()))==u16(0)) {
            return asset_open_error(AssetFailureKind::InvalidName,0);
        }
        position+=1u64;
    }
    let native=native_path(path,units,true);
    if (native.status!=0) { return asset_open_error(AssetFailureKind::System,native.status); }
    u32 access=writing==0 ? 2147483648 : 1073741824;
    u32 creation=writing==0 ? 3 : 4;
    let file=CreateFileW(native.name,access,7,address(),creation,0,handle());
    let status=GetLastError();
    release_native_path(native);
    if (file==INVALID_HANDLE_VALUE) { return asset_open_error(AssetFailureKind::System,status); }
    address buffer=address();
    if (writing!=0) {
        if (status==AlreadyExists) {
            let truncate=asset_truncate(file);
            if (truncate!=0) {
                CloseHandle(file);
                return asset_open_error(AssetFailureKind::System,truncate);
            }
        }
        buffer=HeapAlloc(GetProcessHeap(),0,AssetOutputCapacity);
        if (buffer==address()) {
            CloseHandle(file);
            return asset_open_error(AssetFailureKind::System,8);
        }
    }
    return AssetFile(file,buffer,0u64,AssetFailure(AssetFailureKind::None,0));
}

extern "C" AssetFailure close_asset_file(address owner) on cpu {
    let file=unsafe_position<AssetFile>(owner);
    if (file.buffer!=address()) { HeapFree(GetProcessHeap(),0,file.buffer); }
    CloseHandle(file.file);
    return file.failure;
}

struct AssetRead { u32 bytes; bool ok; };

AssetRead asset_read(address owner, address output, u32 bytes) on cpu {
    u32 received=0;
    let status=ReadFile(unsafe_position<AssetFile>(owner).file,output,bytes,received,address());
    if (status!=i32(0)) { return AssetRead(received,true); }
    let error=GetLastError();
    if (error==BrokenPipe) { return AssetRead(0,true); }
    unsafe_position<AssetFile>(owner).failure=AssetFailure(AssetFailureKind::System,error);
    return AssetRead(0,false);
}

extern "C" u32 asset_read_exact(address owner, address output, u64 bytes) on cpu {
    u64 completed=0u64;
    while (completed<bytes) {
        let count=u32(min(bytes-completed,4294967295u64));
        let part=asset_read(owner,asset_offset(output,completed),count);
        if (!part.ok) { return 0; }
        if (part.bytes==0) {
            unsafe_position<AssetFile>(owner).failure=AssetFailure(AssetFailureKind::UnexpectedEnd,0);
            return 0;
        }
        completed+=u64(part.bytes);
    }
    return 1;
}

extern "C" BldataLength asset_length(address owner) on cpu {
    let file=unsafe_position<AssetFile>(owner).file;
    let kind=GetFileType(file);
    if (kind==FileTypeDisk) {
        i64 bytes=i64(0);
        if (GetFileSizeEx(file,bytes)!=i32(0)) {
            return BldataLength(u64(bytes),BldataLengthKind::Disk);
        }
        unsafe_position<AssetFile>(owner).failure=AssetFailure(AssetFailureKind::System,GetLastError());
        return BldataLength(0u64,BldataLengthKind::Error);
    }
    if (kind==0) {
        let error=GetLastError();
        if (error!=0) {
            unsafe_position<AssetFile>(owner).failure=AssetFailure(AssetFailureKind::System,error);
            return BldataLength(0u64,BldataLengthKind::Error);
        }
    }
    return BldataLength(0u64,BldataLengthKind::Unknown);
}

extern "C" FileTail asset_tail(address owner) on cpu {
    u8 byte=u8(0);
    let part=asset_read(owner,address_of(byte),1);
    if (!part.ok) { return FileTail::Error; }
    return part.bytes==0 ? FileTail::End : FileTail::Extra;
}

u32 asset_write(address owner, address input, u64 bytes) on cpu {
    let file=unsafe_position<AssetFile>(owner).file;
    u64 completed=0u64;
    while (completed<bytes) {
        u32 written=0;
        let count=u32(min(bytes-completed,4294967295u64));
        if (WriteFile(file,asset_offset(input,completed),count,written,address())==i32(0)) {
            unsafe_position<AssetFile>(owner).failure=AssetFailure(AssetFailureKind::System,GetLastError());
            return 0;
        }
        if (written==0) {
            unsafe_position<AssetFile>(owner).failure=AssetFailure(AssetFailureKind::WriteZero,0);
            return 0;
        }
        completed+=u64(written);
    }
    return 1;
}

extern "C" u32 asset_flush(address owner) on cpu {
    let file=unsafe_position<AssetFile>(owner);
    unsafe_position<AssetFile>(owner).pending=0u64;
    return asset_write(owner,file.buffer,file.pending);
}

extern "C" u32 asset_write_all(address owner, address input, u64 bytes) on cpu {
    let pending=unsafe_position<AssetFile>(owner).pending;
    if (bytes>AssetOutputCapacity-pending && asset_flush(owner)==0) { return 0; }
    if (bytes>=AssetOutputCapacity) { return asset_write(owner,input,bytes); }
    let file=unsafe_position<AssetFile>(owner);
    if (bytes!=0u64) { memcpy(asset_offset(file.buffer,file.pending),input,bytes); }
    unsafe_position<AssetFile>(owner).pending=file.pending+bytes;
    return 1;
}
