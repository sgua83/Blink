module bootstrap.spirv_envelope;
import bootstrap.ir_dataflow;
import bootstrap.ir_reduction;
import bootstrap.scalar_values;
import bootstrap.shader_requirements;
import bootstrap.spirv_collective;
import bootstrap.spirv_control;
import bootstrap.spirv_memory;
import bootstrap.spirv_ops;
import bootstrap.spirv_words;
import codec.builtin_type;
import codec.ir_dataflow;
import codec.type_layout;

struct ShaderPass {
    EntryPass kind; u32 numeric; usize parameter; u32 word; u32 arguments;
};

struct WorkgroupLayout { u32 scan; u32 local_index; u32 ranks; u32 words; };

struct ShaderBodyDomain {
    usize indirect;
    usize selection_binding;
    usize prefix_binding;
    u32 prefix_word;
    u32 has_prefix;
    u32 fixed;
    u32 has_fixed;
    u32 scan_count;
    u32 count_word;
    u32 width;
    u32 scan_width;
    u32 width_shift;
    u32 record_bytes;
    u32 page_bytes;
    u32 continuation_id;
    u32 continuation_bytes;
};

struct ShaderInvocation {
    u32 count; u32 active;
    array<u32,2> groups;
    u32 local; u32 run; u32 end;
    u32 shared; u32 shared_pointer;
};

struct CustomKernel {
    Span source_fields;
    Span value_fields;
    usize combine_registers;
    Span initial;
    Span source;
    Span projected;
    Span left;
    Span right;
    Span result;
    u32 source_word;
    u32 target_word;
};

struct ShaderBodyInput {
    u32 operation;
    EntryPass pass;
    u32 selection;
    u32 scan_local;
    u32 tile_scope;
    Span tile_fragments;
    Node source_operation;
    ShaderInstructions code;
    address custom_kernel;
    Span buffers;
    usize scan_source;
    usize segment_counter;
    u32 segment_count_word;
    u32 single_group;
    usize selection_source;
    usize selection_target;
    u32 selection_word;
    address streams;
    ShaderBodyDomain domain;
    u32 local_input;
    u32 run;
    u32 end;
    u32 shared;
    u32 shared_pointer;
    array<u32,2> rank_inputs;
    u32 ballot_type;
    usize sort_parameter;
};

struct TilePhaseSource {
    address context;
    cfn<Span,address> load;
    cfn<TilePhaseView,address,usize> ensures memory(read) phase;
};

struct ShaderBodySource {
    BlockHost block;
    TilePhaseSource phases;
    cfn<CollectiveComponent,address,usize> component;
};

struct ShaderModuleRequest {
    u32 operation;
    EntryPass pass;
    u32 selected;
    u32 summary_words;
    u32 scan_width;
    u32 numeric;
    u32 float64;
    u32 integer8;
    u32 integer16;
    u32 acceleration;
    u32 position_fetch;
    u32 descriptor_indexing;
};

struct ShaderModulePlan {
    WorkgroupLayout workgroup;
    Features features;
    u32 subgroup_mask;
};

struct ShaderCount { usize binding; u32 word; u32 present; };

struct ShaderDomainSource {
    usize domain;
    ShaderCount prefix;
    ShaderCount selection;
    u32 capacity;
    u32 fixed_capacity;
    usize indirect;
    usize auxiliary;
    usize selection_target;
    usize scan_source;
    usize segment_counter;
    u32 segment_count_word;
};

struct ShaderTileLayout {
    u32 width;
    u32 present;
    u64 narrow_cells;
    u64 wide_cells;
    u64 scratch_words;
};

struct ShaderPageShape {
    u32 page_bytes;
    u32 scan_width_shift;
    u32 record_bytes;
    u32 continuation_id;
    u32 continuation_bytes;
};

struct ShaderStorageSource {
    ShaderInstructions code;
    Span register_types;
    Span placed;
    Span tiles;
    Span fragments;
    Span rays;
    usize local_slots;
};

struct ShaderAssemblyInput {
    ShaderModuleRequest module_request;
    ShaderPass pass;
    ShaderDomainSource domain;
    ShaderTileLayout tile;
    ShaderPageShape paging;
    ShaderStorageSource storage;
    Node operation;
    address custom_kernel;
    Span buffers;
    usize textures;
    usize accelerations;
    u32 uniform_bytes;
    u32 publishes_summary;
};

struct ShaderAssemblySource {
    FunctionStorageHost locals;
    TilePhaseSource phases;
    TextureSampling textures;
    cfn<BuiltinScalar,address,usize> scalar;
    cfn<BinaryOperation,address> binary;
    cfn<CollectiveComponent,address,usize> component;
};

struct ShaderOutput {
    address context;
    cfn<address,address,usize> reserve;
};

struct ShaderAssemblyResult {
    ShaderFailure failure;
    u64 words;
    u64 shared_bytes;
};

struct WorkgroupDeclaration {
    WorkgroupLayout layout;
    u32 subgroup_mask;
    u32 ballot;
    u32 width;
    u64 narrow_cells;
    u64 wide_cells;
    u64 scratch_words;
};

struct SharedArray { u32 variable; u32 pointer; };

struct WorkgroupVariables {
    u64 shared_bytes;
    u32 local;
    u32 rank_id;
    u32 rank_lane;
    u32 ballot;
    u32 lane;
    u32 size;
    u32 id;
    u32 tile_words;
    SharedArray reduction;
    SharedArray tile;
    SharedArray tile_wide;
};

extern "C" ShaderPass shader_pass(EntryPass kind, usize parameter, u32 word) on cpu;

extern "C" ReductionInput custom_kernel_preparation(Node operation,u32 entry,EntryPass pass,Host ir) on cpu
    requires nonzero(ir.inspect);

extern "C" ShaderAssemblyResult assemble_shader_stage(ShaderAssemblyInput input, read ShaderCodeRequirements code,
    ShaderAssemblySource source, ShaderOutput output) on cpu
    requires nonzero(input.module_request.scan_width)
    requires nonzero(source.locals.ir.inspect) requires nonzero(source.locals.local_type)
    requires nonzero(source.locals.next_local) requires nonzero(source.phases.load) requires nonzero(source.phases.phase)
    requires nonzero(source.textures.declaration) requires nonzero(source.scalar) requires nonzero(source.binary)
    requires nonzero(source.component) requires nonzero(output.reserve);
