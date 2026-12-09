module bootstrap.artifact_buffer;
import blink.windows.memory;

extern "C" void abort() on cpu from "ucrtbase.dll";


bool reserve(inout ArtifactBuffer buffer,u64 length) on cpu {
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
    if (unsafe_position<ArtifactBuffer>(context).failed) { return; }
    u64 length = unsafe_position<ArtifactBuffer>(context).length;
    if (count > 0xffffffffffffffffu64 - length ||
        !reserve(unsafe_position<ArtifactBuffer>(context),length + count)) {
        unsafe_position<ArtifactBuffer>(context).failed = true;
        return;
    }
    address data = unsafe_position<ArtifactBuffer>(context).data;
    RtlMoveMemory(unsafe_address(address_bits(data) + length),bytes,count);
    unsafe_position<ArtifactBuffer>(context).length = length + count;
}

extern "C" void release_artifact_bytes(address data) on cpu {
    if (data != address()) { HeapFree(GetProcessHeap(),0,data); }
}

extern "C" u64 completed_artifact_length(address owner) on cpu {
    let output = unsafe_position<ArtifactBuffer>(owner);
    if (output.failed) { abort(); }
    return output.length;
}
