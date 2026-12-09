module bootstrap.native_import;
import bootstrap.bindings;
import bootstrap.host_file;
import bootstrap.object_read;
import blink.windows.coff;
import bootstrap.archive;
import blink.windows.path_core;

struct NativeArchiveWrite { HostBytes bytes; u32 archive; u32 imports; u32 coff; };
extern "C" NativeArchiveWrite write_native_archive(address imports,BindingBytes runtime) on cpu;


struct HostArchiveSource { ReadBytes name; ReadBytes input; };
struct HostArchiveProduct {
    ReadBytes failed_member;
    ReadBytes invalid_name;
    u32 headers_error;
    HostArchiveStatus content;
    NativeArchiveWrite written;
};
extern "C" HostArchiveProduct collect_host_archive(address source,u64 count,u64 format,BindingBytes runtime) on cpu;
extern "C" HostArchiveProduct collect_module_archive(address source,u64 count,u64 format) on cpu;

enum ArchiveInputProblem:u32 { Read=0; Directory=1; Name=2; Allocation=3; };
struct ArchiveInputIssue {
    ArchiveInputProblem problem;
    u32 open_status;
    HostReadError read;
    ArchiveReadResult directory;
    ReadBytes bytes;
};
struct ArchivePathReport {
    address context;
    cfn<void,address,ArchiveInputIssue> input;
    cfn<void,address,HostArchiveProduct> member;
};
enum ArchivePathWrite:u32 { Rejected()=0; Output(HostWriteResult)=1; };
extern "C" ArchivePathWrite write_archive_paths(address paths,u64 count,UnitSpan output,u64 format,BindingBytes runtime,
    bool host_archive,ArchivePathReport report) on cpu
    requires nonzero(report.input) requires nonzero(report.member);
