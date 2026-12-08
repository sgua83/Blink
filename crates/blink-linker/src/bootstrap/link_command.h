module bootstrap.link_command;
import bootstrap.export_output;
import bootstrap.artifact_encoding;
import bootstrap.host_file;
import bootstrap.plugin_paths;

struct ImageExportPath { OutputDirectory native_path; EncodedBytes name; bool text; };
struct ImageExportResult {
    u32 open_status;
    u32 read_kind;
    u32 read_code;
    u32 envelope_status;
    OutputIo write;
    u32 assembly_status;
};

// Rows and path encodings are borrowed through the native product call.
// The product lends the assembled bytes to the original output consumer.
struct LinkCommandHost {
    cfn<u32,ImageExportPath,PluginInputIssue,cfn<void,address,u64>> plugin_failure;
    cfn<EncodedBytes> version;
    cfn<u32,address,u64,ImageExportPath,cfn<void,address,u64>> link;
    cfn<u32,address,u64,ImageExportPath,cfn<void,address,u64>> archive;
    cfn<u32,address,u64,ImageExportPath,cfn<void,address,u64>> host_archive;
    cfn<u32,address,u64,ImageExportPath,u64,u64,cfn<void,address,u64>> stack_report;
    cfn<u32,EncodedBytes,address,cfn<void,address,EncodedBytes>,cfn<void,address,u64>> gpu_image;
    cfn<u32,address,u64,EncodedBytes,EncodedBytes,address,cfn<void,address,EncodedBytes>,cfn<void,address,u64>> cpu_image;
    cfn<void,ImageExportPath,address,cfn<void,address,address,u64>> display_path;
    cfn<u32,ImageExportResult,cfn<void,address,u64>> image_result;
    cfn<u32,HostWriteResult,cfn<void,address,u64>> output_result;
};

extern "C" u32 run_link_command(LinkCommandHost host) on cpu
    requires nonzero(host.plugin_failure) requires nonzero(host.version)
    requires nonzero(host.link) requires nonzero(host.archive) requires nonzero(host.host_archive)
    requires nonzero(host.stack_report) requires nonzero(host.gpu_image) requires nonzero(host.cpu_image)
    requires nonzero(host.display_path) requires nonzero(host.image_result) requires nonzero(host.output_result);
