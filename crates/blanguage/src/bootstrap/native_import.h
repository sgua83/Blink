module bootstrap.native_import;
import bootstrap.bindings;
import bootstrap.host_file;

struct NativeArchiveWrite { HostBytes bytes; u32 archive; u32 imports; u32 coff; };
extern "C" NativeArchiveWrite write_native_archive(address host,address imports,BindingBytes runtime) on cpu;
