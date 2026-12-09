module blink.windows.native_rows;
import blink.windows.memory;

extern "C" never abort() on cpu from "ucrtbase.dll";

struct ScratchArenaState {
    address current;
    u64 used;
    u64 capacity;
    address chunks;
};

struct ScratchChunk {
    address previous;
    u64 capacity;
    u64 total_size;
    u64 is_virtual;
};

Rows empty_rows() on cpu { return Rows(unsafe_address(0u64), 0u64, 0u64); }

void free_bytes(address bytes) on cpu {
    if (address_bits(bytes) != 0u64) { HeapFree(GetProcessHeap(), 0, bytes); }
}

bool reserve_one(inout Rows rows, u64 stride) on cpu requires nonzero(stride) {
    if (rows.count < rows.capacity) { return true; }
    u64 capacity = rows.capacity == 0u64 ? 4u64 : rows.capacity * 2u64;
    address data = rows.capacity == 0u64
        ? HeapAlloc(GetProcessHeap(), 0, capacity * stride)
        : HeapReAlloc(GetProcessHeap(), 0, rows.data, capacity * stride);
    if (address_bits(data) == 0u64) { return false; }
    rows.data = data;
    rows.capacity = capacity;
    return true;
}

void shift_rows(Rows rows, u64 index, u64 stride) on cpu {
    if (index == rows.count) { return; }
    u64 base = address_bits(rows.data);
    RtlMoveMemory(unsafe_address(base + (index + 1u64) * stride), unsafe_address(base + index * stride),
        (rows.count - index) * stride);
}

extern "C" address alloc_bytes(u64 bytes) on cpu {
    address data = HeapAlloc(GetProcessHeap(), 0, bytes);
    if (address_bits(data) == 0u64) { abort(); }
    return data;
}

extern "C" address alloc_zeroed(u64 bytes) on cpu {
    address data = HeapAlloc(GetProcessHeap(), 8, bytes);
    if (address_bits(data) == 0u64) { abort(); }
    return data;
}

extern "C" address realloc_bytes(address data, u64 bytes) on cpu {
    address grown = address_bits(data) == 0u64
        ? HeapAlloc(GetProcessHeap(), 0, bytes)
        : HeapReAlloc(GetProcessHeap(), 0, data, bytes);
    if (address_bits(grown) == 0u64) { abort(); }
    return grown;
}

extern "C" void copy_bytes(address destination, address source, u64 bytes) on cpu {
    if (bytes == 0u64 || address_bits(destination) == address_bits(source)) { return; }
    RtlMoveMemory(destination, source, bytes);
}

extern "C" void zero_bytes(address destination, u64 bytes) on cpu {
    if (bytes == 0u64) { return; }
    u64 base = address_bits(destination);
    u64 offset = 0u64;
    while (offset + 8u64 <= bytes) {
        unsafe_position<u64>(unsafe_address(base + offset)) = 0u64;
        offset += 8u64;
    }
    while (offset < bytes) {
        unsafe_position<u8>(unsafe_address(base + offset)) = u8(0);
        offset += 1u64;
    }
}

extern "C" never abort_memory() on cpu { abort(); }

void free_scratch_chunk(address chunk) on cpu {
    if (unsafe_position<ScratchChunk>(chunk).is_virtual != 0u64) {
        VirtualFree(chunk, 0u64, 0x8000);
    } else {
        HeapFree(GetProcessHeap(), 0, chunk);
    }
}

extern "C" address scratch_create() on cpu {
    u64 total = 8192u64;
    address slab = HeapAlloc(GetProcessHeap(), 0, total);
    if (address_bits(slab) == 0u64) { abort(); }
    u64 header = size_of<ScratchArenaState>();
    unsafe_position<ScratchArenaState>(slab) = ScratchArenaState(
        unsafe_address(address_bits(slab) + header), 0u64, total - header, address());
    return slab;
}

extern "C" void scratch_destroy(address arena) on cpu {
    if (address_bits(arena) == 0u64) { return; }
    address chunk = unsafe_position<ScratchArenaState>(arena).chunks;
    while (address_bits(chunk) != 0u64) {
        address previous = unsafe_position<ScratchChunk>(chunk).previous;
        free_scratch_chunk(chunk);
        chunk = previous;
    }
    HeapFree(GetProcessHeap(), 0, arena);
}

void scratch_grow(address arena, u64 aligned) on cpu {
    ScratchArenaState state = unsafe_position<ScratchArenaState>(arena);
    u64 header = size_of<ScratchChunk>();
    u64 required = header + aligned;
    u64 target = 65536u64;
    if (address_bits(state.chunks) != 0u64) {
        u64 previous_total = unsafe_position<ScratchChunk>(state.chunks).total_size;
        target = previous_total < 524288u64 ? previous_total * 2u64 : 1048576u64;
    }
    u64 rounded = (required + 65535u64) & ~65535u64;
    u64 total = rounded > target ? rounded : target;
    address chunk = VirtualAlloc(address(), total, 0x3000, 0x04);
    if (address_bits(chunk) == 0u64) { abort(); }
    u64 usable = total - header;
    unsafe_position<ScratchChunk>(chunk) = ScratchChunk(state.chunks, usable, total, 1u64);
    unsafe_position<ScratchArenaState>(arena).current = unsafe_address(address_bits(chunk) + header);
    unsafe_position<ScratchArenaState>(arena).used = 0u64;
    unsafe_position<ScratchArenaState>(arena).capacity = usable;
    unsafe_position<ScratchArenaState>(arena).chunks = chunk;
}

extern "C" address scratch_alloc(address arena, u64 bytes) on cpu {
    if (bytes == 0u64) { return address(); }
    if (bytes > 9223372036854775800u64) { abort(); }
    u64 aligned = (bytes + 7u64) & ~7u64;
    ScratchArenaState state = unsafe_position<ScratchArenaState>(arena);
    if (aligned > state.capacity - state.used) {
        scratch_grow(arena, aligned);
        state = unsafe_position<ScratchArenaState>(arena);
    }
    address pointer = unsafe_address(address_bits(state.current) + state.used);
    unsafe_position<ScratchArenaState>(arena).used = state.used + aligned;
    return pointer;
}

extern "C" address scratch_alloc_zeroed(address arena, u64 bytes) on cpu {
    address pointer = scratch_alloc(arena, bytes);
    zero_bytes(pointer, bytes);
    return pointer;
}
