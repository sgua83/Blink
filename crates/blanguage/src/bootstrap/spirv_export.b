module bootstrap.spirv_export;
import bootstrap.spirv_observation;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,usize bytes) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap,u32 flags,address data,usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap,u32 flags,address data) on cpu from "KERNEL32.dll";
extern "C" void RtlMoveMemory(address destination,address source,usize bytes) on cpu from "KERNEL32.dll";

struct Buffer { address data; u64 length; u64 capacity; bool failed; };

bool reserve(inout Buffer buffer,u64 length) on cpu {
    if (length <= buffer.capacity) { return true; }
    u64 capacity = length;
    if (capacity < 256u64) { capacity = 256u64; }
    if (buffer.capacity <= 0x7fffffffffffffffu64) {
        u64 doubled = buffer.capacity * 2u64;
        if (doubled > capacity) { capacity = doubled; }
    }
    handle heap = GetProcessHeap();
    address data;
    if (buffer.data == address()) { data = HeapAlloc(heap,0,capacity); }
    else { data = HeapReAlloc(heap,0,buffer.data,capacity); }
    if (data == address()) { return false; }
    buffer.data = data;
    buffer.capacity = capacity;
    return true;
}

extern "C" void append_encoded(address context,address bytes,u64 count) on cpu {
    if (count == 0u64) { return; }
    if (unsafe_position<Buffer>(context).failed) { return; }
    u64 length = unsafe_position<Buffer>(context).length;
    if (count > 0xffffffffffffffffu64 - length ||
        !reserve(unsafe_position<Buffer>(context),length + count)) {
        unsafe_position<Buffer>(context).failed = true;
        return;
    }
    address data = unsafe_position<Buffer>(context).data;
    RtlMoveMemory(unsafe_address(address_bits(data) + length),bytes,count);
    unsafe_position<Buffer>(context).length = length + count;
}

extern "C" void release_spirv(address data) on cpu {
    if (data != address()) { HeapFree(GetProcessHeap(),0,data); }
}

extern "C" Encoding encode_spirv(address words,u64 count) on cpu {
    Buffer summary = Buffer(address(),0u64,0u64,false);
    Buffer instructions = Buffer(address(),0u64,0u64,false);
    Buffer diagnostic = Buffer(address(),0u64,0u64,false);
    let append = c_function(append_encoded);
    Host host = Host(address_of(summary),address_of(instructions),address_of(diagnostic),append);
    ReadOutcome decoded = read_module(Words(words,count),host);

    if (decoded.valid && !instructions.failed) {
        finish(host.summary,Text(instructions.data,instructions.length),append);
    }
    release_spirv(instructions.data);

    if (summary.failed || instructions.failed || diagnostic.failed) {
        release_spirv(summary.data);
        release_spirv(diagnostic.data);
        return Encoding(EncodedBytes(address(),0u64),0xffffffffffffffffu64,EncodeStatus::NoMemory);
    }
    if (decoded.valid) {
        release_spirv(diagnostic.data);
        return Encoding(EncodedBytes(summary.data,summary.length),decoded.word_offset,EncodeStatus::Ready);
    }
    release_spirv(summary.data);
    return Encoding(EncodedBytes(diagnostic.data,diagnostic.length),decoded.word_offset,EncodeStatus::FormatError);
}
