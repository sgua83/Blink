module bootstrap.native_import;
import bootstrap.bindings;
import bootstrap.host_file;
import bootstrap.object_read;
import blink.windows.coff;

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
