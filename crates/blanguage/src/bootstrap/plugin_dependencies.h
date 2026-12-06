module bootstrap.plugin_dependencies;
import bootstrap.plugin_json;
import bootstrap.plugin_package;
import bootstrap.plugin_paths;
import blink.windows.path_core;

UnitSpan plugin_root(UnitSpan directory) on cpu;
result<OpenPlugin,PluginError> open_dependency(read OpenPlugin package,UnitSpan root,JsonValue requirement) on cpu;
result<void,PluginError> bind_plugin_artifact(read OpenPlugin package,PluginArtifact artifact) on cpu;
