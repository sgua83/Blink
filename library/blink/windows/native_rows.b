module blink.windows.native_rows;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap, u32 flags, u64 size) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap, u32 flags, address data, u64 size) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap, u32 flags, address data) on cpu from "KERNEL32.dll";
extern "C" void RtlMoveMemory(address output, address input, u64 size) on cpu from "KERNEL32.dll";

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
