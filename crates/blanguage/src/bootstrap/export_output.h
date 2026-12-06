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
struct ImageExportResult {
    u32 open_status;
    u32 read_kind;
    u32 read_code;
    u32 envelope_status;
    OutputIo write;
    u32 assembly_status;
};
struct AssembledImage { EncodedBytes image; u32 status; };
enum ImageProduct:u32 { Deployment=0; GpuLibrary=1; };

extern "C" ImageExportResult link_entry_image(ImageExportPath source, ImageExportPath target,
    u64 input_count, ImageProduct product, ArtifactSink report, address cpu_context,
    cfn<AssembledImage,address,EncodedBytes,EncodedBytes> assemble_cpu,
    cfn<AssembledImage,address,EncodedBytes> assemble_gpu) on cpu
    requires nonzero(report.append) requires nonzero(assemble_cpu) requires nonzero(assemble_gpu);
