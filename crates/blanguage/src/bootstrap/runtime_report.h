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

enum RuntimeArchiveStatus:u32 {
    Ready=0; InvalidJson=1; Filenames=2; Multiple=3; Missing=4; MissingLibraries=5;
    System=6; Read=7; Publish=8; CargoFailed=9; InvalidText=10;
};
struct RuntimeArchiveDelivery { RuntimeArchiveStatus status; u32 system; StorageError read; HostPublishResult publication; };

struct RuntimeCargoReportHost {
    address context;
    cfn<void,address,ReportPart> library;
    cfn<u32,address,ReportPart> validate;
    cfn<void,address,ReportPart> diagnostic;
};
// Borrow actual Cargo output and paths through synchronous delivery.
extern "C" RuntimeArchiveDelivery finish_runtime_cargo(u32 succeeded,ReportPart stdout,ReportPart stderr,
    ReportPart cache,UnitSpan workspace,RuntimeCargoReportHost host,address identity) on cpu
    requires nonzero(host.library) requires nonzero(host.validate) requires nonzero(host.diagnostic);

// Reports and manifest text borrow validated UTF-8. The archive transfers its decoded buffer.
extern "C" void collect_runtime_libraries(ReportPart first, ReportPart list, address context,
    cfn<void,address,ReportPart> emit, address identity) on cpu requires nonzero(emit);
