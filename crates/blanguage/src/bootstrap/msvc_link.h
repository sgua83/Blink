module bootstrap.msvc_link;
import blink.windows.path_core;
import bootstrap.bindings;
import bootstrap.cli;
import bootstrap.host_sdk;
import bootstrap.host_file;
import bootstrap.metadata;
import bootstrap.native_select;
import bootstrap.native_resources;

enum LinkInputKind:u32 { Archive=0; Code=1; Imports=2; Resources=3; };
struct LinkInput { HostFilePart bytes; u32 failed; };
struct LinkArchive { HostFilePart bytes; usize libraries; usize exports; };
struct LinkLaunch { UnitSpan directory; UnitSpan identity; };
struct LinkHost {
    address context;
    cfn<LinkArchive,address,usize> ensures memory(read) archive;
    cfn<BindingBytes,address,usize,bool,usize> ensures memory(read) name;
    cfn<ResourceRow,address,u64> ensures memory(read) resource;
    cfn<LinkInput,address,LinkInputKind,usize> input;
    cfn<void,address> consumed;
    cfn<UnitSpan,address> sdk;
    cfn<UnitSpan,address> program_files;
    cfn<LinkLaunch,address> launch;
    cfn<HostFilePart,address,u64> pe;
};
struct LinkBindings { MetadataBytes header; MetadataBytes rust; MetadataBytes prefix; };
struct LinkRequest {
    UnitSpan path;
    UnitSpan parent;
    EntryPlan plan;
    LinkBindings bindings;
    BindingBytes sdk_prefix;
    usize objects;
};
enum MsvcFailure:u32 { None=0; InvalidTool=1; InvalidText=2; TextLength=3; TextSystem=4; };
enum LinkOutputFailure:u32 { None=0; Native=1; MissingArchive=2; LibraryName=3; NoProduct=4; };
struct LinkResult {
    HostWriteResult written;
    HostProcessOutput process;
    HostWide diagnostic;
    u32 cleanup;
    MsvcFailure failure;
    u32 status;
    MsvcDiscovery discovery;
    LinkOutputFailure output;
    ResourceIssue resources;
    u32 coff;
};
extern "C" LinkResult deliver_link_output(LinkRequest request,LinkHost host) on cpu
    requires nonzero(host.archive) requires nonzero(host.name) requires nonzero(host.resource)
    requires nonzero(host.input) requires nonzero(host.consumed) requires nonzero(host.sdk)
    requires nonzero(host.program_files) requires nonzero(host.launch) requires nonzero(host.pe);
