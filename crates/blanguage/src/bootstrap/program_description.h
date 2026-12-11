module bootstrap.program_description;
import codec.ir_dataflow;
import codec.ir_inspection;

struct ReportText { address data; u64 length; };

struct ReportSink {
    address context;
    cfn<void,address,address,u64> append;
};

struct ReportBuffer {
    ReportText name;
    ReportText type_name;
    u64 fields;
    u32 access;
    u32 stride;
    u32 count;
    u32 fixed_count;
};

struct ReportField { ReportText name; ReportText type_name; u32 offset; };

struct ReportTexture {
    ReportText name;
    ReportText dimension;
    ReportText format;
    u32 count;
    u32 fixed_count;
    u32 access;
};

struct ReportRelation {
    ReportText domain;
    ReportText counter;
    u32 offset;
    u32 bytes;
    u32 word;
};

struct ReportStage {
    ReportText domain;
    address reads_data;
    u64 reads_count;
    address writes_data;
    u64 writes_count;
    Span registers;
    u64 locals;
    u64 prefix_binding;
    u32 prefix_word;
    u32 prefix_present;
    u64 selection_binding;
    u32 selection_word;
    u32 selection_present;
    IrValue operation;
    Span code;
    u64 tile_count;
};

struct ReportTile {
    ReportText binding;
    ReportText type_name;
    u64 index;
    u32 word;
    u32 from_input;
};

extern "C" void describe_program(ReportText name,u64 source_stages,u64 stages,u64 buffers,u64 uniforms,
    u64 accelerations,u64 textures,u64 requirements,u64 guarantees,u32 target,u32 uniform_bytes,u32 subgroup_flags,
    address context,
    cfn<ReportBuffer,address,u64> buffer,cfn<ReportField,address,u64,u64> field_fn,
    cfn<ReportField,address,u64> uniform,cfn<ReportText,address,u64> acceleration,
    cfn<ReportTexture,address,u64> texture,cfn<ReportRelation,address,u32,u64> relation,
    cfn<ReportStage,address,u64> stage,cfn<u64,address,u64,address> tile_budget,
    cfn<ReportTile,address,u64,u64> tile,
    ReportSink sink,IrHost host) on cpu
    requires nonzero(sink.append)
    requires nonzero(buffer) requires nonzero(field_fn)
    requires nonzero(uniform) requires nonzero(acceleration) requires nonzero(texture)
    requires nonzero(relation) requires nonzero(stage)
    requires nonzero(tile_budget) requires nonzero(tile)
    requires nonzero(host.project) requires nonzero(host.visit) requires nonzero(host.raw)
    requires nonzero(host.ir.inspect) requires nonzero(host.instruction);

extern "C" void describe_gpu_stage(ReportSink sink,u64 index,u64 shared_bytes) on cpu
    requires nonzero(sink.append);

