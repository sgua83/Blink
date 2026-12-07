module blink.windows.memory;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap, u32 flags, usize bytes) on cpu from "KERNEL32.dll";
extern "C" address HeapReAlloc(handle heap, u32 flags, address data, usize bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap, u32 flags, address data) on cpu from "KERNEL32.dll";
extern "C" void RtlMoveMemory(address destination, address source, usize bytes) on cpu from "KERNEL32.dll";

extern "C" address VirtualAlloc(address base, u64 size, u32 kind, u32 protection) on cpu from "KERNEL32.dll";
extern "C" i32 VirtualFree(address base, u64 size, u32 kind) on cpu from "KERNEL32.dll";
extern "C" i32 VirtualProtect(address base, u64 size, u32 protection, write u32 old_protection) on cpu
    ensures initialized(old_protection, returned != 0) from "KERNEL32.dll";
