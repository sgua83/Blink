module bootstrap.msvc_link;
import blink.windows.path_core;
import bootstrap.bindings;
import bootstrap.cli;
import bootstrap.host_sdk;

enum LinkInputKind:u32 { Archive=0; Code=1; Imports=2; Resources=3; };
struct LinkInput { HostFilePart bytes; u32 failed; };
struct LinkSources {
    MsvcGroup libraries;
    MsvcGroup exports;
    BindingBytes sdk_prefix;
    usize archives;
    usize objects;
};
struct LinkPaths {
    UnitSpan directory;
    UnitSpan executable;
    UnitSpan output;
    MsvcGroup search_paths;
    UnitSpan identity;
    u64 stack_reserve;
    u32 import_library;
};
struct LinkHost {
    address context;
    cfn<LinkInput,address,LinkInputKind,usize> input;
    cfn<void,address> consumed;
    cfn<UnitSpan,address> sdk;
};
enum MsvcFailure:u32 { None=0; InvalidTool=1; InvalidText=2; TextLength=3; TextSystem=4; };
struct LinkResult { HostWriteResult written; HostProcessOutput process; u32 cleanup; MsvcFailure failure; u32 status; };
extern "C" LinkResult link_selected(LinkSources sources,LinkPaths paths,LinkHost host) on cpu
    requires nonzero(host.input) requires nonzero(host.consumed) requires nonzero(host.sdk);
