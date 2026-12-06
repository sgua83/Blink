module bootstrap.host_file;
import blink.windows.path_core;

struct HostFileOpen { handle file; u32 status; };

extern "C" HostFileOpen open_host_file(address path, usize units, u32 access, u32 share, u32 creation, u32 flags) on cpu;

struct TemporaryIdentity { array<u16,32> units; u32 status; };
TemporaryIdentity temporary_identity() on cpu;

// The caller owns the returned handle, with only shared reading permitted.
extern "C" HostFileOpen open_shared_read(address path, usize units) on cpu;

// The synchronous read borrows the handle and transfers the initialized
// prefix and its native-heap allocation even when the read reports an error.
struct HostReadError { u32 kind; u32 native_code; };
struct HostBytes { address data; u64 length; HostReadError error; };
extern "C" HostBytes read_host_bytes(handle file) on cpu;
extern "C" i32 release_host_bytes(address data) on cpu;

// The handle ends before this call returns. A successful read transfers its buffer.
struct HostFileRead { HostBytes bytes; u32 open_status; };
extern "C" HostFileRead read_host_file(address path, usize units) on cpu;

enum HostWriteKind:u32 { Written=0; OpenError=1; WriteError=2; NoProgress=3; CloseError=4; };
struct HostWriteResult { HostWriteKind kind; u32 status; };

extern "C" HostWriteResult write_host_bytes(handle file, address data, usize bytes) on cpu;

// The path and bytes are borrowed until the synchronous file operation returns.
extern "C" HostWriteResult write_host_input(address path, usize units, address data, usize bytes) on cpu;
extern "C" HostWriteResult write_host_output(address path, usize units, address data, usize bytes) on cpu;
extern "C" HostWriteResult create_host_output(address path, usize units, address data, usize bytes) on cpu;
extern "C" u32 remove_host_input(address path, usize units) on cpu;
// The caller owns this completed runtime workspace. Children are opened relative to their parent handle.
extern "C" u32 remove_runtime_workspace(address path, usize units) on cpu;

struct HostFilePart { address data; usize bytes; };

extern "C" HostWriteResult write_object_stack_report(UnitSpan input, UnitSpan output, UnitSpan parent,
    address context, cfn<HostFilePart,address> render) on cpu requires nonzero(render);

struct ReportFile { UnitSpan path; handle file; };

// A false result leaves the consumer's diagnostic in its context.
extern "C" bool write_disk_stack_report(address files, usize count, UnitSpan output, UnitSpan parent,
    address context, cfn<bool,address,HostBytes> accept, cfn<HostFilePart,address> render,
    write HostWriteResult written) on cpu
    requires nonzero(accept) requires nonzero(render)
    ensures initialized(written, returned);

struct HostPublishResult { HostWriteResult written; u32 replacement; u32 cleanup; };
// Publishes the borrowed parts through the one newly opened temporary file.
extern "C" HostPublishResult publish_file_parts(address target,usize target_units,
    address temporary,usize temporary_units,address parts,usize count,u32 replace_existing) on cpu;
