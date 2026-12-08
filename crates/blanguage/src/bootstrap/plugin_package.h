module bootstrap.plugin_package;
import bootstrap.plugin_json;
import blink.windows.path_core;

struct PluginDescription {
    JsonValue identity;
    JsonValue version;
    JsonValue artifacts;
};

struct PluginArtifact {
    JsonValue kind;
    JsonValue target;
    JsonValue path;
    JsonValue requires;
};

enum ManifestError : u32 { Description()=1; Identity()=2; Artifacts()=3; Entry()=4; Repeated()=5; System(u32)=6; };

result<PluginDescription,ManifestError> read_description(JsonText text) on cpu;
// Advance over the original declarations in order. Invalid kind marks the end.
PluginArtifact next_artifact<const K:u32,const T:u32>(JsonText text,JsonValue artifacts,inout usize at,
    read array<u8,K> kind,read array<u8,T> target) on cpu;
result<PluginArtifact,ManifestError> select_artifact<const K:u32,const T:u32>(JsonText text,PluginDescription package,
    read array<u8,K> kind,read array<u8,T> target) on cpu;
result<PluginArtifact,ManifestError> select_native_host_archive(JsonText text,PluginDescription package) on cpu;
bool valid_name(UnitSpan units) on cpu;
bool valid_version(UnitSpan units) on cpu;
