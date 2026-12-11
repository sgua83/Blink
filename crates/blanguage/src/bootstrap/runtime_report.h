module bootstrap.runtime_report;
import blink.windows.native_rows;
import blink.windows.path_core;
import bootstrap.plugin_paths;

struct RuntimeLibraries {
    Rows rows;
    address arena;
    PluginInputIssue issue;
};

// Collects validated UTF-8 archive paths and toolchain library arguments into owned arena rows.
extern "C" RuntimeLibraries collect_runtime_libraries(UnitSpan root) on cpu;
extern "C" void release_runtime_libraries(RuntimeLibraries list) on cpu;
