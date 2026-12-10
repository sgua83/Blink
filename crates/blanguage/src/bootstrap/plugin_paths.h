module bootstrap.plugin_paths;
import bootstrap.plugin_json;
import bootstrap.plugin_package;
import bootstrap.host_file;
import blink.windows.path;
import blink.windows.path_core;

enum PluginError : u32 {
    Native(u32)=1;
    Source(HostReadError)=2;
    Description(ManifestError)=3;
    DirectoryIdentity()=4;
    ArtifactPath()=5;
    OutsidePackage()=6;
    Dependency()=7;
    Exists(ExistsError)=9;
    AmbiguousDependency()=10;
    DependencyVersion()=11;
    InstallRoot()=12;
};
struct OpenPlugin { NativePath directory; JsonText text; PluginDescription description; };
struct PluginInputIssue { u32 kind; u32 detail; };

PluginInputIssue describe_plugin_error(PluginError error) on cpu;
result<OpenPlugin,PluginError> open_plugin_path(UnitSpan manifest) on cpu;

// Consumes the owned absolute manifest path once its source and directory are resolved.
result<OpenPlugin,PluginError> open_plugin_file(NativePath manifest) on cpu;
result<NativePath,PluginError> plugin_artifact_path(read OpenPlugin package,PluginArtifact artifact,
    read array<u16,3> extension) on cpu;
UnitSpan native_span(NativePath path) on cpu;
UnitSpan parent_span(UnitSpan path) on cpu;
UnitSpan leaf_span(UnitSpan path) on cpu;
void close_plugin(OpenPlugin package) on cpu;
NativePath manifest_path(UnitSpan directory,UnitSpan name) on cpu;
NativePath join_ascii<const N:u32>(UnitSpan base,read array<u8,N> part) on cpu;
