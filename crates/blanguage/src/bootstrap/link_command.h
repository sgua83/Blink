module bootstrap.link_command;
import bootstrap.export_output;
import bootstrap.artifact_encoding;

struct LinkCommandHost {
    address context;
    cfn<void,address,u64> append_input;
    cfn<void,address,address,u64> diagnostic;
    cfn<void,address,address,u64> help;
    cfn<void,address> version;
    cfn<u32,address,u64> link;
    cfn<u32,address,u64> archive;
    cfn<AssembledImage,address,EncodedBytes> assemble_gpu_library;
    cfn<u32,address,u64> host_archive;
    cfn<u32,address,u64,u64,u64> stack_report;
    cfn<void,address,u64,address,u64> complete;
    cfn<void,address,ImageExportResult> image;
    cfn<AssembledImage,address,EncodedBytes,EncodedBytes> assemble_image;
    cfn<void,address,address,u64> append_image_report;
};

extern "C" void run_link_command(address arguments, address paths, u64 count, LinkCommandHost host) on cpu
    requires nonzero(host.append_input) requires nonzero(host.diagnostic) requires nonzero(host.help)
    requires nonzero(host.version) requires nonzero(host.link) requires nonzero(host.archive) requires nonzero(host.assemble_gpu_library)
    requires nonzero(host.host_archive) requires nonzero(host.stack_report) requires nonzero(host.complete)
    requires nonzero(host.image) requires nonzero(host.assemble_image) requires nonzero(host.append_image_report);

