module bootstrap.msvc_link;
import blink.windows.path_core;
import bootstrap.bindings;
import bootstrap.combine;
import bootstrap.host_sdk;
import bootstrap.host_file;
import bootstrap.native_select_types;
import bootstrap.native_resources;
import bootstrap.plugin_paths;

struct LinkRequest {
    UnitSpan path;
    UnitSpan parent;
    address handles;
    BindingBytes runtime_library;
};
// The original process-heap allocation owns the selected UTF-16 span.
struct HostWide {
    address data;
    u32 first;
    u32 units;
    i32 status;
};

enum MsvcDiscovery:u32 {
    Found=0; System=1; Locator=2; MissingTools=3; FileRead=4;
    VersionText=5; SdkRoot=6; MissingSdk=7; InvalidPath=8; TextLength=9;
};
enum MsvcFailure:u32 { None=0; InvalidTool=1; InvalidText=2; TextLength=3; TextSystem=4; };
enum LinkOutputFailure:u32 {
    None=0; Native=1; MissingArchive=2; LibraryName=3; NoProduct=4;
    MissingProgramFiles=5; MissingSdkRoot=6;
};
struct LinkArchiveStatus { u32 archive; u32 imports; u32 coff; };
struct LinkResult {
    HostWriteResult written;
    HostProcessOutput process;
    HostWide diagnostic;
    PluginInputIssue plugin_issue;
    CombineIssue combine;
    u64 pe_error;
    u32 reloc_status;
    u32 reloc_kind;
    u32 cleanup;
    MsvcFailure failure;
    u32 status;
    MsvcDiscovery discovery;
    LinkOutputFailure output;
    ResourceIssue resources;
    LinkArchiveStatus archive;
};
extern "C" LinkResult deliver_link_output(LinkRequest request,read SelectProduct product) on cpu;
