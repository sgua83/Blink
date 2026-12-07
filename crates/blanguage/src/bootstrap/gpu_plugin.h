module bootstrap.gpu_plugin;
import bootstrap.plugin_paths;
import blink.windows.path_core;

// The resource decoder borrows the bytes only for the duration of the call.
// It returns 0 for a different program, 1 for the selected entry or 2 on a read error.
extern "C" PluginInputIssue load_gpu_plugin(UnitSpan manifest,UnitSpan _entry,address context,
    cfn<u32,address,address,usize> decode) on cpu requires nonzero(decode);
