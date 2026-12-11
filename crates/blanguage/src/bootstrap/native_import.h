module bootstrap.native_import;
import bootstrap.bindings;
import bootstrap.host_file;
import bootstrap.object_read;
import blink.windows.coff;
import bootstrap.archive;
import blink.windows.path_core;

struct NativeArchiveWrite { HostBytes bytes; u32 archive; u32 imports; u32 coff; };
extern "C" NativeArchiveWrite write_native_archive(address imports,BindingBytes runtime) on cpu;

enum ArchivePathKind:u32 { Output=0; Message=1; ReadIo=2; InvalidUtf8=3; };
struct ArchivePathOutcome {
    ArchivePathKind kind;
    u32 open_status;
    HostWriteResult write;
    HostReadError read;
    HostBytes message;
    HostBytes member_name;
};
extern "C" ArchivePathOutcome write_archive_paths(address paths,u64 count,UnitSpan output,u64 format,
    BindingBytes runtime,u32 host_archive) on cpu;

// Formats object/COFF/metadata/archive diagnostic text into the caller's UTF-8 buffer.
extern "C" u64 format_object_error(u32 group,u32 code,address out,u64 cap) on cpu;
extern "C" u64 format_archive_read_error(ArchiveReadResult result,address out,u64 cap) on cpu;
