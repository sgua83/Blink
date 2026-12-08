module bootstrap.link_command;
import bootstrap.export_output;
import bootstrap.artifact_encoding;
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
struct AssembledImage { EncodedBytes image; u32 status; };

// The command owns the path encodings through every synchronous host call.
struct LinkCommandHost {
    address context;
    cfn<void,address,ImageExportPath> append_input;
    cfn<void,address,ImageExportPath,PluginInputIssue> plugin_failure;
    cfn<void,address,address,u64> diagnostic;
    cfn<void,address,address,u64> help;
    cfn<void,address> version;
    cfn<u32,address,ImageExportPath> link;
    cfn<u32,address,ImageExportPath> archive;
    cfn<AssembledImage,address,EncodedBytes> assemble_gpu_library;
    cfn<u32,address,ImageExportPath> host_archive;
    cfn<u32,address,ImageExportPath,u64,u64> stack_report;
    cfn<void,address,ImageExportPath,u64,address,u64> complete;
    cfn<void,address,ImageExportResult> image;
    cfn<AssembledImage,address,EncodedBytes,EncodedBytes> assemble_image;
    cfn<void,address,address,u64> append_image_report;
};

extern "C" void run_link_command(LinkCommandHost host) on cpu
    requires nonzero(host.append_input) requires nonzero(host.plugin_failure)
    requires nonzero(host.diagnostic) requires nonzero(host.help)
    requires nonzero(host.version) requires nonzero(host.link) requires nonzero(host.archive) requires nonzero(host.assemble_gpu_library)
    requires nonzero(host.host_archive) requires nonzero(host.stack_report) requires nonzero(host.complete)
    requires nonzero(host.image) requires nonzero(host.assemble_image) requires nonzero(host.append_image_report);

