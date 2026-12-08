module bootstrap.export_output;

struct OutputDirectory { address data; u64 length; };
struct OutputIo { u32 kind; u32 status; };

// The directory owns a NUL-terminated UTF-16 name through all writes.
extern "C" u32 prepare_export_directory(OutputDirectory directory) on cpu;
// The filename and payload are borrowed only through this synchronous write.
extern "C" OutputIo write_export_output(OutputDirectory directory,address name,u64 name_bytes,
    address data,u64 bytes) on cpu;
