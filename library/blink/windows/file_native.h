module blink.windows.file_native;

const handle INVALID_HANDLE_VALUE=unsafe_handle(18446744073709551615u64);

extern "C" handle CreateFileW(address path,u32 access,u32 sharing,address security,
    u32 creation,u32 flags,handle template_file) on cpu
    from "KERNEL32.dll";
extern "C" u32 GetFileAttributesW(address path) on cpu from "KERNEL32.dll";
extern "C" i32 ReadFile(handle file,address buffer,u32 capacity,write u32 received,
    address overlapped) on cpu from "KERNEL32.dll";
extern "C" i32 WriteFile(handle file,address buffer,u32 bytes,write u32 written,
    address overlapped) on cpu from "KERNEL32.dll";

extern "C" i32 SetFileInformationByHandle(handle file,i32 information_class,
    address information,u32 bytes) on cpu from "KERNEL32.dll";
