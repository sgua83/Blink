module blink.windows.native_error;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize bytes) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap,u32 flags,address memory,usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address memory) on cpu from "KERNEL32.dll";
extern "C" void RtlMoveMemory(address output,address input,usize bytes) on cpu from "KERNEL32.dll";
extern "C" never abort() on cpu from "ucrtbase.dll";

struct ErrorBuffer { address bytes; usize length; usize capacity; };
struct ConsumedPosition { usize base; usize extent; };
struct NativeError { ErrorBuffer text; ErrorBuffer positions; };

address byte_at(address bytes,usize offset) on cpu {
    return unsafe_address(address_bits(bytes)+offset);
}

void reserve_error_buffer(inout ErrorBuffer buffer,usize required) on cpu {
    if(required<=buffer.capacity) { return; }
    let capacity=max(required,max(16u64,buffer.capacity*2u64));
    let heap=GetProcessHeap();
    let bytes=buffer.bytes==address() ? HeapAlloc(heap,0,capacity)
        : HeapReAlloc(heap,0,buffer.bytes,capacity);
    if(bytes==address()) { abort(); }
    buffer.bytes=bytes;
    buffer.capacity=capacity;
}

void append_error_buffer(inout ErrorBuffer buffer,address bytes,usize count) on cpu {
    if(count==0u64) { return; }
    let start=buffer.length;
    let length=start+count;
    reserve_error_buffer(buffer,length);
    RtlMoveMemory(byte_at(buffer.bytes,start),bytes,count);
    buffer.length=length;
}

extern "C" address new_native_error(address text,usize length) on cpu {
    let owner=HeapAlloc(GetProcessHeap(),0,size_of<NativeError>());
    if(owner==address()) { abort(); }
    let empty=ErrorBuffer(address(),0u64,0u64);
    unsafe_position<NativeError>(owner)=NativeError(empty,empty);
    append_error_buffer(unsafe_position<NativeError>(owner).text,text,length);
    return owner;
}

extern "C" address native_error_text(address owner,address length) on cpu {
    let text=unsafe_position<NativeError>(owner).text;
    unsafe_position<usize>(length)=text.length;
    return text.length==0u64 ? owner : text.bytes;
}

extern "C" void drop_native_error(address owner) on cpu {
    let heap=GetProcessHeap();
    let error=unsafe_position<NativeError>(owner);
    if(error.positions.bytes!=address()) { HeapFree(heap,0,error.positions.bytes); }
    if(error.text.bytes!=address()) { HeapFree(heap,0,error.text.bytes); }
    HeapFree(heap,0,owner);
}

extern "C" address join_native_errors(address primary,address secondary) on cpu {
    let other=unsafe_position<NativeError>(secondary);
    u8 line_feed=u8(10);
    append_error_buffer(unsafe_position<NativeError>(primary).text,address_of(line_feed),1u64);
    append_error_buffer(unsafe_position<NativeError>(primary).text,other.text.bytes,other.text.length);
    append_error_buffer(unsafe_position<NativeError>(primary).positions,other.positions.bytes,other.positions.length);
    drop_native_error(secondary);
    return primary;
}

extern "C" void consume_native_error_position(address owner,usize base,usize extent) on cpu {
    let position=ConsumedPosition(base,extent);
    append_error_buffer(unsafe_position<NativeError>(owner).positions,address_of(position),size_of<ConsumedPosition>());
}

extern "C" u32 native_error_position_consumed(address owner,usize base,usize extent) on cpu {
    if(owner==address()) { return 0; }
    let positions=unsafe_position<NativeError>(owner).positions;
    usize offset=0u64;
    while(offset<positions.length) {
        let consumed=unsafe_position<ConsumedPosition>(byte_at(positions.bytes,offset));
        if(base>=consumed.base) {
            let relative=base-consumed.base;
            if(relative<=consumed.extent && extent<=consumed.extent-relative) { return 1; }
        }
        offset+=size_of<ConsumedPosition>();
    }
    return 0;
}
