module bootstrap.plugin_inputs;
import blink.windows.path_core;

// The callback borrows canonical UTF-16 names until it returns.
struct PluginInputIssue { u32 kind; u32 detail; };
extern "C" PluginInputIssue resolve_module_inputs(address packages,UnitSpan manifest,address context,
    cfn<void,address,UnitSpan> archive) on cpu requires nonzero(archive);
extern "C" void close_module_inputs(address packages) on cpu;
extern "C" PluginInputIssue resolve_runtime_inputs(UnitSpan root,address context,
    cfn<void,address,UnitSpan,UnitSpan> inputs) on cpu requires nonzero(inputs);
