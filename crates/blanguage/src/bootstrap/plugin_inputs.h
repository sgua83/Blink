module bootstrap.plugin_inputs;
import blink.windows.path_core;
import bootstrap.plugin_paths;

// The callback borrows canonical UTF-16 names until it returns.
extern "C" PluginInputIssue resolve_module_inputs(address packages,UnitSpan manifest,address context,
    cfn<void,address,UnitSpan> archive) on cpu requires nonzero(archive);
// Each selected archive is transferred to the callback, including on failure.
PluginInputIssue resolve_owned_module_inputs(address packages,UnitSpan manifest,address context,
    cfn<u32,address,NativePath> archive) on cpu requires nonzero(archive);
extern "C" void close_module_inputs(address packages) on cpu;
extern "C" PluginInputIssue resolve_runtime_inputs(UnitSpan root,address context,
    cfn<void,address,UnitSpan,UnitSpan> inputs) on cpu requires nonzero(inputs);
