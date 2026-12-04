module bootstrap.runtime_report;
import bootstrap.ast_storage;
import bootstrap.host_sdk;
import bootstrap.host_file;
import blink.windows.path_core;

struct ReportPart { address data; usize bytes; };

// The paths and settings are borrowed through the synchronous process wait.
// directory and workspace include their original terminating NUL in storage.
struct RuntimeCargoRequest { UnitSpan directory; UnitSpan workspace; ReportPart cache; ReportPart value_archive; };
extern "C" HostProcessOutput launch_runtime_cargo(RuntimeCargoRequest request,usize jobs,usize mask,u16 group) on cpu;

// Package is the UTF-8 Cargo manifest directory. The caller borrows the returned paths through delivery.
struct RuntimeWorkspace { UnitSpan directory; UnitSpan path; ReportPart cache; };
struct RuntimeWorkspaceOpen { RuntimeWorkspace workspace; u32 status; };
extern "C" RuntimeWorkspaceOpen prepare_runtime_workspace(ReportPart package) on cpu;
extern "C" u32 finish_runtime_workspace(RuntimeWorkspace workspace) on cpu;

enum RuntimeArchiveStatus:u32 {
    Ready=0; System=6; Read=7; Publish=8; Reported=9; InvalidText=10;
};
struct RuntimeArchiveDelivery { RuntimeArchiveStatus status; u32 system; StorageError read; HostPublishResult publication; };

struct RuntimeCargoReportHost {
    address context;
    cfn<void,address,ReportPart> library;
    cfn<void,address,ReportPart> invalid_text;
    cfn<void,address,ReportPart> diagnostic;
};
// Borrow actual Cargo output and paths through synchronous delivery.
extern "C" RuntimeArchiveDelivery finish_runtime_cargo(u32 succeeded,ReportPart stdout,ReportPart stderr,
    ReportPart cache,UnitSpan workspace,RuntimeCargoReportHost host,address identity) on cpu
    requires nonzero(host.library) requires nonzero(host.invalid_text) requires nonzero(host.diagnostic);

// The caller keeps the installed SDK lease and its root path alive during delivery.
extern "C" RuntimeArchiveDelivery read_installed_runtime(UnitSpan root,RuntimeCargoReportHost host,address identity) on cpu
    requires nonzero(host.library) requires nonzero(host.invalid_text);
