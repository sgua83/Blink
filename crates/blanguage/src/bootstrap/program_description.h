module bootstrap.program_description;
import codec.ir_dataflow;
import codec.ir_inspection;
import codec.layout;

struct ReportText { address data; u64 length; };

struct ReportSink {
    address context;
    cfn<void,address,address,u64> append;
};

struct ReportTexture {
    ReportText name;
    ReportText dimension;
    ReportText format;
    u32 count;
    u32 fixed_count;
    u32 access;
};

extern "C" void describe_program(
    IrValue program_value,
    address layout_program,
    LayoutInterface layout_interface,
    cfn<LayoutNode,address> layout_node,
    cfn<LayoutField,address,u64> layout_field,
    u32 subgroup_flags,
    address context,
    cfn<ReportText,address,u64> acceleration,
    cfn<ReportTexture,address,u64> texture,
    cfn<u64,address,u64,u32> tile_budget,
    cfn<u64,address,u64> stage_locals,
    ReportSink sink,
    IrHost host) on cpu
    requires nonzero(sink.append)
    requires nonzero(layout_interface.owner) requires nonzero(layout_interface.buffer) requires nonzero(layout_interface.uniform)
    requires nonzero(layout_node) requires nonzero(layout_field)
    requires nonzero(acceleration) requires nonzero(texture)
    requires nonzero(tile_budget) requires nonzero(stage_locals)
    requires nonzero(host.project) requires nonzero(host.visit) requires nonzero(host.raw)
    requires nonzero(host.ir.inspect) requires nonzero(host.instruction);

extern "C" void describe_gpu_stage(ReportSink sink,u64 index,u64 shared_bytes) on cpu
    requires nonzero(sink.append);
