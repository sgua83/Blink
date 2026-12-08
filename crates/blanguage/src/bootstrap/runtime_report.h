module bootstrap.runtime_report;
import blink.windows.path_core;
import bootstrap.plugin_paths;

struct ReportPart { address data; usize bytes; };

// The callback borrows validated UTF-8 archive paths and toolchain library arguments.
extern "C" PluginInputIssue visit_runtime_libraries(UnitSpan root,address context,
    cfn<void,address,ReportPart> library) on cpu requires nonzero(library);
