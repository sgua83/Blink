module bootstrap.export_output;
import bootstrap.artifact_encoding;

struct OutputDirectory { address data; u64 length; };
struct OutputIo { u32 kind; u32 status; };

// The directory owns a NUL-terminated UTF-16 name through all writes.
extern "C" u32 prepare_export_directory(OutputDirectory directory) on cpu;
// The filename and payload are borrowed only through this synchronous write.
extern "C" OutputIo write_export_output(OutputDirectory directory,address name,u64 name_bytes,
    address data,u64 bytes) on cpu;

struct ImageExportPath { OutputDirectory native_path; EncodedBytes name; bool text; };
struct ImageExportResult { u32 envelope_status; OutputIo write; u64 length; };
extern "C" ImageExportResult write_execution_image(EncodedBytes artifact,OutputDirectory target) on cpu;
extern "C" ImageExportResult export_execution_image(EncodedBytes artifact,ImageExportPath source,
    ImageExportPath target,ArtifactSink report) on cpu requires nonzero(report.append);
