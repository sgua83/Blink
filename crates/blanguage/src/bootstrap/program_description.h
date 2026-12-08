module bootstrap.program_description;
import codec.ir_dataflow;
import codec.ir_inspection;

struct ReportText { address data; u64 length; };
struct ReportNumbers { address data; u64 count; };

struct ReportSink {
    address context;
    cfn<void,address,address,u64> append;
};

struct ProgramRow {
    ReportText name;
    u64 source_stages;
    u64 stages;
    u64 buffers;
    u64 uniforms;
    u64 accelerations;
    u64 textures;
    u64 requirements;
    u64 guarantees;
    u32 target;
    u32 uniform_bytes;
    u32 subgroup;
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

struct ReportIndex { u64 binding; u32 word; u32 present; };

struct ReportStage {
    ReportText domain;
    ReportNumbers reads;
    ReportNumbers writes;
    Span registers;
    u64 locals;
    ReportIndex prefix;
    ReportIndex selection;
    IrValue operation;
    Span code;
    u64 tile_count;
};

struct ReportTileBudget { u64 bytes; u32 width; };

struct ReportTileGroup {
    u64 shared_values;
    u64 phases;
    u64 bytes;
    u64 scratch;
    u32 width;
};

struct ReportTile {
    ReportText binding;
    ReportText type_name;
    u64 index;
    u32 word;
    u32 from_input;
};

struct ReportProgram {
    address context;
    cfn<ProgramRow,address> header;
    cfn<ReportBuffer,address,u64> buffer;
    cfn<ReportField,address,u64,u64> field;
    cfn<ReportField,address,u64> uniform;
    cfn<ReportText,address,u64> acceleration;
    cfn<ReportTexture,address,u64> texture;
    cfn<ReportRelation,address,u32,u64> relation;
    cfn<ReportStage,address,u64> stage;
    cfn<ReportTileBudget,address,u64> tile_budget;
    cfn<ReportTile,address,u64,u64> tile;
};

extern "C" void describe_program(ReportProgram source,ReportSink sink,IrHost host) on cpu
    requires nonzero(sink.append)
    requires nonzero(source.header) requires nonzero(source.buffer) requires nonzero(source.field)
    requires nonzero(source.uniform) requires nonzero(source.acceleration) requires nonzero(source.texture)
    requires nonzero(source.relation) requires nonzero(source.stage)
    requires nonzero(source.tile_budget) requires nonzero(source.tile)
    requires nonzero(host.project) requires nonzero(host.visit) requires nonzero(host.raw)
    requires nonzero(host.ir.inspect) requires nonzero(host.instruction)
    requires nonzero(host.text) requires nonzero(host.string) requires nonzero(host.number);

extern "C" void describe_gpu_stage(ReportSink sink,u64 index,u64 shared_bytes) on cpu
    requires nonzero(sink.append);

