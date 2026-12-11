module blink.windows.system;

struct SystemInfo {
    u16 processor_architecture;
    u16 reserved;
    u32 page_size;
    address minimum_application_address;
    address maximum_application_address;
    usize active_processor_mask;
    u32 number_of_processors;
    u32 processor_type;
    u32 allocation_granularity;
    u16 processor_level;
    u16 processor_revision;
};

extern "C" void GetNativeSystemInfo(write SystemInfo info) on cpu
    from "KERNEL32.dll";

const u32 INFINITE=0xffffffff;
const u32 WAIT_OBJECT_0=0;
const u32 WAIT_ABANDONED=0x00000080;
const u32 WAIT_TIMEOUT=0x00000102;
const u32 WAIT_FAILED=0xffffffff;
const u32 STILL_ACTIVE=259;

extern "C" u32 WaitForSingleObject(handle object,u32 milliseconds) on cpu
    from "KERNEL32.dll";
extern "C" u32 WaitForMultipleObjects(u32 count,address objects,i32 wait_all,u32 milliseconds) on cpu
    from "KERNEL32.dll";

extern "C" i32 CloseHandle(handle object) on cpu
    from "KERNEL32.dll";
extern "C" handle OpenSemaphoreW(u32 access,i32 inherit,address name) on cpu
    from "KERNEL32.dll";
extern "C" i32 ReleaseSemaphore(handle semaphore,i32 amount,address previous) on cpu
    from "KERNEL32.dll";
extern "C" handle CreateEventW(address attributes,i32 manual_reset,i32 initial,address name) on cpu
    from "KERNEL32.dll";
extern "C" i32 SetEvent(handle event) on cpu
    from "KERNEL32.dll";

extern "C" i32 MultiByteToWideChar(u32 page,u32 flags,address bytes,i32 length,address output,i32 size) on cpu
    from "KERNEL32.dll";
extern "C" i32 WideCharToMultiByte(u32 page,u32 flags,address text,i32 units,address output,i32 length,
    address default_char,address used_default) on cpu
    from "KERNEL32.dll";
extern "C" u32 GetTempPathW(u32 capacity,address output) on cpu
    from "KERNEL32.dll";
extern "C" i32 RegGetValueW(handle key,address subkey,address value,u32 flags,
    address type_output,address data,inout u32 size) on cpu
    from "ADVAPI32.dll";

struct SRWLock { address state; };

extern "C" void InitializeSRWLock(write SRWLock lock) on cpu
    from "KERNEL32.dll";
extern "C" void AcquireSRWLockExclusive(address lock) on cpu
    from "KERNEL32.dll";
extern "C" void ReleaseSRWLockExclusive(address lock) on cpu
    from "KERNEL32.dll";
extern "C" void AcquireSRWLockShared(address lock) on cpu
    from "KERNEL32.dll";
extern "C" void ReleaseSRWLockShared(address lock) on cpu
    from "KERNEL32.dll";
extern "C" u8 TryAcquireSRWLockShared(address lock) on cpu
    from "KERNEL32.dll";

struct ConditionVariable { address state; };

extern "C" void InitializeConditionVariable(write ConditionVariable condition) on cpu
    from "KERNEL32.dll";
extern "C" i32 SleepConditionVariableSRW(address condition,address lock,u32 milliseconds,u32 flags) on cpu
    from "KERNEL32.dll";
extern "C" void WakeConditionVariable(address condition) on cpu
    from "KERNEL32.dll";
extern "C" void WakeAllConditionVariable(address condition) on cpu
    from "KERNEL32.dll";

struct SystemMemoryCounters {
    u32 size;
    usize commit_pages;
    usize commit_limit_pages;
    usize peak_commit_pages;
    usize physical_pages;
    usize available_physical_pages;
    usize cache_pages;
    usize kernel_pages;
    usize paged_kernel_pages;
    usize nonpaged_kernel_pages;
    usize page_bytes;
    u32 handles;
    u32 processes;
    u32 threads;
};

i32 system_memory_counters(write SystemMemoryCounters counters) on cpu
    ensures initialized(counters,returned != 0);
