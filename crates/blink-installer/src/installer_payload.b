module installer_payload;
import blink.windows.error;
import blink.windows.file;
import blink.windows.path_core;
import blink.windows.system;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,u64 length) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap,u32 flags,address data,u64 length) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";
extern "C" void RtlMoveMemory(address output,address input,u64 length) on cpu from "KERNEL32.dll";
extern "C" i32 CreateCompressor(u32 algorithm,address allocator,write handle state) on cpu from "cabinet.dll";
extern "C" i32 CloseCompressor(handle state) on cpu from "cabinet.dll";
extern "C" i32 Compress(handle state,address data,u64 length,address output,u64 capacity,write u64 written) on cpu from "cabinet.dll";
extern "C" i32 CreateDecompressor(u32 algorithm,address allocator,write handle state) on cpu from "cabinet.dll";
extern "C" i32 CloseDecompressor(handle state) on cpu from "cabinet.dll";
extern "C" i32 Decompress(handle state,address data,u64 length,address output,u64 capacity,write u64 written) on cpu from "cabinet.dll";

const u64 trailer_length=32u64;
const u64 magic=0x314558454b4e4c42u64;
const u64 max_length=18446744073709551615u64;
const u32 xpress_huffman=4;

address payload_at(address data,u64 offset) on cpu {
    return unsafe_address(address_bits(data)+offset);
}

u32 load_word(address data,u64 offset) on cpu {
    u32 value=0;
    RtlMoveMemory(address_of(value),payload_at(data,offset),4u64);
    return value;
}

u64 load_size(address data,u64 offset) on cpu {
    u64 value=0u64;
    RtlMoveMemory(address_of(value),payload_at(data,offset),8u64);
    return value;
}

void store_word(address data,u64 offset,u32 value) on cpu {
    RtlMoveMemory(payload_at(data,offset),address_of(value),4u64);
}

void store_size(address data,u64 offset,u64 value) on cpu {
    RtlMoveMemory(payload_at(data,offset),address_of(value),8u64);
}

u32 filename_byte(PayloadBytes name,u64 offset) on cpu {
    return u32(unsafe_position<u8>(payload_at(name.data,offset)));
}

bool path_separator(u32 ch) on cpu { return ch==47 || ch==92; }

bool valid_utf8(PayloadBytes name) on cpu {
    u64 index=0u64;
    while (index<name.length) {
        u32 lead=filename_byte(name,index);
        index+=1u64;
        if (lead<128) { continue; }
        if (lead<194 || lead>244) { return false; }
        u64 rest=lead<224 ? 1u64 : (lead<240 ? 2u64 : 3u64);
        if (rest>name.length-index) { return false; }
        u32 next=filename_byte(name,index);
        u32 low=lead==224 ? 160 : (lead==240 ? 144 : 128);
        u32 high=lead==237 ? 159 : (lead==244 ? 143 : 191);
        if (next<low || next>high) { return false; }
        index+=1u64;
        while (rest>1u64) {
            u32 ch=filename_byte(name,index);
            if (ch<128 || ch>191) { return false; }
            index+=1u64;
            rest-=1u64;
        }
    }
    return true;
}

bool valid_name(PayloadBytes name) on cpu {
    if (name.length==0u64 || !valid_utf8(name)) { return false; }
    u32 first=filename_byte(name,0u64);
    if (path_separator(first)) { return false; }
    if (name.length>=2u64 && filename_byte(name,1u64)==58 && (first|32)>=97 && (first|32)<=122) { return false; }
    u64 cursor=0u64;
    while (cursor<name.length) {
        u64 start=cursor;
        while (cursor<name.length && !path_separator(filename_byte(name,cursor))) { cursor+=1u64; }
        u64 size=cursor-start;
        if (size==1u64 && start==0u64 && first==46) { return false; }
        if (size==2u64 && filename_byte(name,start)==46 && filename_byte(name,start+1u64)==46) { return false; }
        if (cursor<name.length) { cursor+=1u64; }
    }
    return true;
}

PayloadBuffer failed(PayloadError error,u32 os_error) on cpu {
    return PayloadBuffer(PayloadBytes(address(),0u64),error,os_error);
}

extern "C" void release_payload(PayloadBytes bytes) on cpu {
    if (bytes.data!=address()) { HeapFree(GetProcessHeap(),0,bytes.data); }
}

PayloadError read_entry(PayloadBytes content,inout u64 offset,write PayloadEntry entry) on cpu {
    entry=PayloadEntry(PayloadBytes(address(),0u64),PayloadBytes(address(),0u64));
    if (offset>content.length || content.length-offset<4u64) { return PayloadError::Layout; }
    u64 name_length=u64(load_word(content.data,offset));
    offset+=4u64;
    if (name_length>content.length-offset) { return PayloadError::Layout; }
    PayloadBytes name=PayloadBytes(payload_at(content.data,offset),name_length);
    offset+=name_length;
    if (content.length-offset<8u64) { return PayloadError::Layout; }
    u64 length=load_size(content.data,offset);
    offset+=8u64;
    if (length>content.length-offset) { return PayloadError::Layout; }
    entry=PayloadEntry(name,PayloadBytes(payload_at(content.data,offset),length));
    offset+=length;
    return PayloadError::None;
}

extern "C" PayloadEntry next_payload_entry(PayloadBytes content,inout PayloadCursor cursor) on cpu {
    PayloadEntry entry=PayloadEntry(PayloadBytes(address(),0u64),PayloadBytes(address(),0u64));
    if (cursor.remaining==0) { return entry; }
    if (read_entry(content,cursor.offset,entry)!=PayloadError::None) { cursor.remaining=0; return entry; }
    cursor.remaining-=1;
    return entry;
}

OpenPayload open_failed(PayloadError error,u32 os_error) on cpu {
    return OpenPayload(failed(error,os_error),0u64,0);
}

extern "C" OpenPayload open_payload(PayloadBytes image) on cpu {
    if (image.length<trailer_length) { return open_failed(PayloadError::Trailer,0); }
    u64 footer=image.length-trailer_length;
    if (load_size(image.data,footer)!=magic) { return open_failed(PayloadError::Trailer,0); }
    u64 start=load_size(image.data,footer+8u64);
    u64 raw_length=load_size(image.data,footer+16u64);
    u64 compressed=load_size(image.data,footer+24u64);
    if (start>footer || compressed!=footer-start || raw_length<4u64) { return open_failed(PayloadError::Layout,0); }

    handle state=handle();
    if (CreateDecompressor(xpress_huffman,address(),state)==0) { return open_failed(PayloadError::Decompression,GetLastError()); }
    address buffer=HeapAlloc(GetProcessHeap(),0,raw_length);
    if (buffer==address()) { CloseDecompressor(state); return open_failed(PayloadError::Allocation,0); }
    u64 written=0u64;
    i32 decoded=Decompress(state,payload_at(image.data,start),compressed,buffer,raw_length,written);
    u32 error=decoded==0 ? GetLastError() : 0;
    i32 closed=CloseDecompressor(state);
    if (decoded!=0 && closed==0) { error=GetLastError(); }
    PayloadBytes bytes=PayloadBytes(buffer,raw_length);
    if (decoded==0 || written!=raw_length || closed==0) { release_payload(bytes); return open_failed(PayloadError::Decompression,error); }

    u32 count=load_word(buffer,0u64);
    u32 remaining=count;
    u64 offset=4u64;
    while (remaining!=0) {
        PayloadEntry entry;
        PayloadError layout=read_entry(bytes,offset,entry);
        if (layout!=PayloadError::None) { release_payload(bytes); return open_failed(layout,0); }
        if (!valid_name(entry.name)) { release_payload(bytes); return open_failed(PayloadError::Name,0); }
        remaining-=1;
    }
    if (offset!=raw_length) { release_payload(bytes); return open_failed(PayloadError::Layout,0); }
    return OpenPayload(PayloadBuffer(bytes,PayloadError::None,0),start,count);
}

PayloadBuffer compress_payload(PayloadBytes stub,PayloadBytes raw) on cpu {
    handle state=handle();
    if (CreateCompressor(xpress_huffman,address(),state)==0) { return failed(PayloadError::Compression,GetLastError()); }
    u64 capacity=0u64;
    i32 measured=Compress(state,raw.data,raw.length,address(),0u64,capacity);
    if (measured==0) {
        u32 error=GetLastError();
        if (error!=122) { CloseCompressor(state); return failed(PayloadError::Compression,error); }
    }
    if (stub.length>max_length-trailer_length || capacity>max_length-stub.length-trailer_length) {
        CloseCompressor(state);
        return failed(PayloadError::Layout,0);
    }
    address output=HeapAlloc(GetProcessHeap(),0,stub.length+capacity+trailer_length);
    if (output==address()) { CloseCompressor(state); return failed(PayloadError::Allocation,0); }
    u64 written=0u64;
    i32 encoded=Compress(state,raw.data,raw.length,payload_at(output,stub.length),capacity,written);
    u32 error=encoded==0 ? GetLastError() : 0;
    i32 closed=CloseCompressor(state);
    if (encoded!=0 && closed==0) { error=GetLastError(); }
    if (encoded==0 || closed==0) {
        release_payload(PayloadBytes(output,0u64));
        return failed(PayloadError::Compression,error);
    }
    if (stub.length!=0u64) { RtlMoveMemory(output,stub.data,stub.length); }
    u64 footer=stub.length+written;
    store_size(output,footer,magic);
    store_size(output,footer+8u64,stub.length);
    store_size(output,footer+16u64,raw.length);
    store_size(output,footer+24u64,written);
    return PayloadBuffer(PayloadBytes(output,footer+trailer_length),PayloadError::None,0);
}

struct RawPayload { address data; u64 size; u64 capacity; };
struct PayloadStatus { PayloadError error; u32 os_error; };

bool reserve_raw(inout RawPayload raw,u64 minimum) on cpu {
    if (minimum<=raw.capacity) { return true; }
    u64 capacity=minimum;
    if (raw.capacity<=max_length/2u64 && raw.capacity*2u64>capacity) { capacity=raw.capacity*2u64; }
    handle heap=GetProcessHeap();
    address data=raw.data==address() ? HeapAlloc(heap,0,capacity) : HeapReAlloc(heap,0,raw.data,capacity);
    if (data==address()) { return false; }
    raw.data=data;
    raw.capacity=capacity;
    return true;
}

PayloadStatus stream_file(handle input,inout RawPayload raw) on cpu {
    while (true) {
        if (raw.capacity==raw.size) {
            if (raw.size>max_length-65536u64) { return PayloadStatus(PayloadError::Layout,0); }
            if (!reserve_raw(raw,raw.size+65536u64)) { return PayloadStatus(PayloadError::Allocation,0); }
        }
        u64 available=raw.capacity-raw.size;
        u32 capacity=available>65536u64 ? 65536 : u32(available);
        u32 received=0;
        if (ReadFile(input,payload_at(raw.data,raw.size),capacity,received,address())==0) {
            return PayloadStatus(PayloadError::File,GetLastError());
        }
        if (received==0) { return PayloadStatus(PayloadError::None,0); }
        raw.size+=u64(received);
    }
}

PayloadStatus read_owned_file(address name,u64 units,inout RawPayload raw) on cpu {
    NativePath path=native_path(name,units,true);
    if (path.status!=0) { return PayloadStatus(PayloadError::File,path.status); }
    handle input=CreateFileW(path.name,0x80000000,7,address(),3,0x80,handle());
    u32 error=input==INVALID_HANDLE_VALUE ? GetLastError() : 0;
    release_native_path(path);
    if (input==INVALID_HANDLE_VALUE) { return PayloadStatus(PayloadError::File,error); }
    PayloadStatus status=stream_file(input,raw);
    i32 closed=CloseHandle(input);
    if (status.error!=PayloadError::None) { return status; }
    if (closed==0) { return PayloadStatus(PayloadError::File,GetLastError()); }
    return status;
}

extern "C" PayloadBuffer read_installer_file(address name,u64 units) on cpu {
    RawPayload raw=RawPayload(address(),0u64,0u64);
    PayloadStatus status=read_owned_file(name,units,raw);
    PayloadBytes bytes=PayloadBytes(raw.data,raw.size);
    if (status.error!=PayloadError::None) { release_payload(bytes); return failed(status.error,status.os_error); }
    return PayloadBuffer(bytes,PayloadError::None,0);
}

PayloadStatus append_file(PayloadFile source,inout RawPayload raw) on cpu {
    if (source.name.length>4294967295u64 || !valid_name(source.name)) { return PayloadStatus(PayloadError::Name,0); }
    u64 header=12u64+source.name.length;
    if (header>max_length-raw.size) { return PayloadStatus(PayloadError::Layout,0); }
    if (!reserve_raw(raw,raw.size+header)) { return PayloadStatus(PayloadError::Allocation,0); }
    store_word(raw.data,raw.size,u32(source.name.length));
    u64 name_start=raw.size+4u64;
    RtlMoveMemory(payload_at(raw.data,name_start),source.name.data,source.name.length);
    u64 length_field=name_start+source.name.length;
    raw.size+=header;
    u64 start=raw.size;
    PayloadStatus status=read_owned_file(source.path,source.path_units,raw);
    if (status.error!=PayloadError::None) { return status; }
    store_size(raw.data,length_field,raw.size-start);
    return status;
}

extern "C" PayloadBuffer pack_files(PayloadBytes stub,address files,u32 count) on cpu {
    RawPayload raw=RawPayload(address(),4u64,0u64);
    if (!reserve_raw(raw,4u64)) { return failed(PayloadError::Allocation,0); }
    store_word(raw.data,0u64,count);
    u32 index=0;
    while (index<count) {
        PayloadFile source=unsafe_position<PayloadFile>(payload_at(files,u64(index)*size_of<PayloadFile>()));
        PayloadStatus status=append_file(source,raw);
        if (status.error!=PayloadError::None) {
            release_payload(PayloadBytes(raw.data,raw.size));
            return failed(status.error,status.os_error);
        }
        index+=1;
    }
    PayloadBytes bytes=PayloadBytes(raw.data,raw.size);
    PayloadBuffer result=compress_payload(stub,bytes);
    release_payload(bytes);
    return result;
}
