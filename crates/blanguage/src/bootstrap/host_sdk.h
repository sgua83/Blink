module bootstrap.host_sdk;
import bootstrap.ast_storage;
import blink.windows.path_core;

// This prefix is written into installed application objects and interpreted by the linker.
const u32 SDK_RUNTIME_PREFIX_BYTES = 24;
const array<u8,SDK_RUNTIME_PREFIX_BYTES> SDK_RUNTIME_PREFIX = "crates/blcompute/native/";

// The path and shared VERSION handle are held through the last SDK input consumer.
struct BlinkSdkInput { UnitSpan root; handle version; };
struct BlinkSdkOpen { BlinkSdkInput sdk; u32 status; u32 missing_root; };
extern "C" BlinkSdkOpen open_installed_blink_sdk() on cpu;
extern "C" void release_installed_blink_sdk(BlinkSdkInput sdk) on cpu;

// The original process-heap allocation owns the selected UTF-16 span.
struct HostWide {
    address data;
    u32 first;
    u32 units;
    i32 status;
};

enum HostText:u32 { LinkOutput=0; InstallationPath=1; ToolVersion=2; };

extern "C" HostWide read_sdk_root() on cpu;
extern "C" HostWide decode_host_text(address input, i32 bytes, HostText kind) on cpu;
extern "C" i32 release_host_wide(address data) on cpu;

struct CompilerSlot { usize index; u32 status; };
struct CompilerProcessor { u16 group; u8 number; };
struct AssignedProcessor { usize mask; u16 group; };
enum ProcessorSelectionError:u32 { None=0; Empty=1; Duplicate=2; OutsideMask=3; };
struct CompilerSlotSelection { address pool; ProcessorSelectionError error; };
// The compiler owns the pool through the last worker and returns every held slot.
extern "C" address create_compiler_slots(usize workers) on cpu;
extern "C" CompilerSlotSelection create_bound_compiler_slots(usize workers,address processors) on cpu;
extern "C" CompilerSlot take_compiler_slot(address pool,u32 wait) on cpu;
extern "C" void release_compiler_slot(address pool,usize slot) on cpu;
extern "C" void drop_compiler_slots(address pool) on cpu;
extern "C" AssignedProcessor compiler_slot_processor(address pool,usize slot) on cpu;
extern "C" u32 bind_compiler_thread(u16 group,usize mask) on cpu;

// The worker borrows its compiler's pool or inherited semaphore through its last use.
struct CompilerLease { u64 lock; address pool; handle semaphore; usize slot; u32 active; };
extern "C" CompilerLease start_compiler_lease(address pool,handle semaphore,usize slot) on cpu;
extern "C" AssignedProcessor compiler_lease_processor(address lease) on cpu;
extern "C" u32 return_compiler_lease(address lease,cfn<void,handle> release_shared) on cpu
    requires nonzero(release_shared);
extern "C" u32 resume_compiler_lease(address lease,cfn<u32,handle> acquire_shared) on cpu
    requires nonzero(acquire_shared);

struct SdkVersionResult { u32 units; u32 status; };

// pattern borrows units UTF-16 code units followed by NUL. selected holds 260 units.
extern "C" SdkVersionResult find_sdk_version(address pattern, usize units, address selected) on cpu;

struct HostProcessOutput {
    SourceBytes stdout;
    SourceBytes stderr;
    u32 exit_code;
    u32 status;
};

// The caller borrows a NUL-terminated executable and consecutive NUL-terminated UTF-16 arguments.
extern "C" HostProcessOutput run_host_process(address executable, usize units,
    address arguments, usize argument_units) on cpu;
extern "C" HostProcessOutput capture_host_process(address executable, usize units,
    address arguments, usize argument_units, u32 flags) on cpu;

// The native launcher holds its pipes until both streams finish. A nonzero mask
// attaches the selected processor group before Cargo's first instruction.
extern "C" HostProcessOutput run_compiler_process(address directory, address arguments,
    usize argument_units, usize mask, u16 group) on cpu;

// Paths own the original Windows heap allocations, including the terminating NUL.
// The link caller borrows them through argument construction and process completion.
enum MsvcDiscovery:u32 {
    Found=0; System=1; Locator=2; MissingTools=3; FileRead=4;
    VersionText=5; SdkRoot=6; MissingSdk=7; InvalidPath=8; TextLength=9;
};
struct MsvcTools {
    array<UnitSpan,4> paths;
    HostProcessOutput output;
    MsvcDiscovery failure;
    u32 status;
};
extern "C" MsvcTools discover_msvc_tools(UnitSpan program_files) on cpu;

extern "C" UnitSpan join_tool_path(UnitSpan base,UnitSpan tail) on cpu;
