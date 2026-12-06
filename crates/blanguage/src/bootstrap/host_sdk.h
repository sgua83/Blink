module bootstrap.host_sdk;
import bootstrap.host_file;
import blink.windows.path_core;

// This prefix is written into installed application objects and interpreted by the linker.
const u32 SDK_RUNTIME_PREFIX_BYTES = 24;
const array<u8,SDK_RUNTIME_PREFIX_BYTES> SDK_RUNTIME_PREFIX = "crates/blcompute/native/";

// The path and shared VERSION handle are held through the last SDK input consumer.
struct BSdkInput { UnitSpan root; handle version; };
struct BSdkOpen { BSdkInput sdk; u32 status; u32 missing_root; };
extern "C" BSdkOpen open_installed_blink_sdk() on cpu;
extern "C" void release_installed_blink_sdk(BSdkInput sdk) on cpu;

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

struct SdkVersionResult { u32 units; u32 status; };

// pattern borrows units UTF-16 code units followed by NUL. selected holds 260 units.
extern "C" SdkVersionResult find_sdk_version(address pattern, usize units, address selected) on cpu;

struct HostProcessOutput {
    HostBytes stdout;
    HostBytes stderr;
    u32 exit_code;
    u32 status;
};

// The caller borrows a NUL-terminated executable and consecutive NUL-terminated UTF-16 arguments.
extern "C" HostProcessOutput run_host_process(address executable, usize units,
    address arguments, usize argument_units) on cpu;
extern "C" HostProcessOutput capture_host_process(address executable, usize units,
    address arguments, usize argument_units, u32 flags) on cpu;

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
