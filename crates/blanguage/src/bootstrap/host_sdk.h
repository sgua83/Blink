module bootstrap.host_sdk;
import bootstrap.host_file;
import blink.windows.path_core;

// Installed native-link inputs identify package artifacts relative to the SDK root.
const u32 SDK_RUNTIME_PREFIX_BYTES = 8;
const array<u8,SDK_RUNTIME_PREFIX_BYTES> SDK_RUNTIME_PREFIX = "Plugins/";

// The path and shared VERSION handle are held through the last SDK input consumer.
struct BSdkInput { UnitSpan root; handle version; };
struct BSdkOpen { BSdkInput sdk; u32 status; u32 missing_root; };
extern "C" BSdkOpen open_installed_blink_sdk() on cpu;
extern "C" void release_installed_blink_sdk(BSdkInput sdk) on cpu;

extern "C" i32 release_host_wide(address data) on cpu;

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

struct HostPipe { handle read_end; handle write_end; u32 status; };
struct HostChild { handle process; u32 status; };
struct HostProcessExit { u32 exit_code; u32 status; };

extern "C" HostPipe create_uninherited_host_pipe() on cpu;
// The input remains owned by the caller. The child receives only the duplicated standard streams.
extern "C" HostChild start_attached_host_process(UnitSpan executable, UnitSpan arguments, UnitSpan directory, handle input) on cpu;
extern "C" HostProcessExit finish_host_child(handle process) on cpu;

extern "C" UnitSpan join_tool_path(UnitSpan base,UnitSpan tail) on cpu;
