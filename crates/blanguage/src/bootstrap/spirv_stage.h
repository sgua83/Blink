module bootstrap.spirv_stage;
import bootstrap.spirv_envelope;
import spirv.scan_roles;
import codec.ir_dataflow;
import codec.type_layout;
import bootstrap.shader_requirements;

struct StageTextureBindings {
    address bindings;
    usize count;
    cfn<TextureDeclaration,address,usize> declaration;
};
struct StageEntryInput {
    ScanShape shape; u32 prefix; u32 root_add;
    usize keys; usize prefix_binding; u32 prefix_word;
    u32 workgroup_width;
    StageTextureBindings textures;
};
struct StageEntryRequest { ShaderPass pass; u32 flags; };
struct StageWordBuffer { address data; usize count; usize capacity; };
struct StageShaderResult { StageWordBuffer words; u64 shared_bytes; u32 emitted; };
enum StageFinish:u32 { Absent=0; Scatter=1; Segmented=2; RootAdd=3; };
struct AdditionalStageShader { StageWordBuffer words; u32 ranks; };
struct ShaderStageProduct {
    StageWordBuffer main; StageWordBuffer tail; StageWordBuffer scan_add; StageWordBuffer finish;
    StageWordBuffer dispatch; StageWordBuffer selector;
    address additional; usize additional_count;
    u64 shared_bytes; StageFinish finish_role;
};
enum StageKernelSlot:u32 { Main=0; Tail=1; Add=2; Temporary=3; Original=4; };
struct StageFinishName { address data; usize length; };
struct StageEntrySink {
    address context;
    cfn<ShaderPass,EntryPass,usize,u32> pass;
    cfn<void,address,ShaderPass,StageKernelSlot> prepare;
    cfn<StageShaderResult,address,StageEntryRequest,StageKernelSlot,TextureSampling> emit;
    cfn<void,address,usize> texture;
    cfn<void,address,address,u32,StageFinishName> complete;
};

// Compile-time facts shared by stage products and single-stage emission.
struct StageRoute {
    EntryOperation operation;
    u32 summary_words;
    u32 root_add;
    usize sort_keys;
};
extern "C" StageRoute stage_route(Node operation, Span buffers, Host host) on cpu
    requires nonzero(host.inspect);

enum GpuStageStatus:u32 { Ready=0; CpuProgram=1; PageWidth=2; };
extern "C" GpuStageStatus gpu_stage_status(Span buffers, usize stages, u32 page_bytes, u32 cpu, Host host) on cpu
    requires nonzero(host.inspect);

struct StageDescriptor {
    StageRoute route;
    ShaderCount prefix;
    ShaderCount selection;
    ShaderCount capacity;
    u32 workgroup_width;
    StageTextureBindings textures;
};
extern "C" void emit_stage_product(StageDescriptor stage, StageEntrySink sink) on cpu
    requires nonzero(sink.pass) requires nonzero(sink.prepare) requires nonzero(sink.emit)
    requires nonzero(sink.texture) requires nonzero(sink.complete)
    requires nonzero(stage.textures.declaration);

struct StageFeatures {
    u32 float64;
    u32 integer8;
    u32 integer16;
    u32 acceleration;
    u32 descriptor_indexing;
    ExecutionBuffers buffers;
};
struct ShaderStageInput {
    StageRoute route;
    ShaderPass pass;
    usize domain;
    ShaderCount prefix;
    ShaderCount selection;
    ShaderCount capacity;
    ShaderCount segment_count;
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
    StageFeatures features;
    u32 position_fetch;
};
extern "C" ShaderAssemblyResult assemble_entry_shader(ShaderStageInput input, read ShaderCodeRequirements facts,
    ShaderAssemblySource source, ShaderOutput output,
    cfn<ShaderAssemblyResult,ShaderAssemblyInput,address,ShaderAssemblySource,ShaderOutput> assemble) on cpu
    requires nonzero(assemble) requires nonzero(source.locals.ir.inspect) requires nonzero(source.locals.local_type)
    requires nonzero(source.locals.next_local) requires nonzero(source.phases.load) requires nonzero(source.phases.phase)
    requires nonzero(source.textures.declaration) requires nonzero(source.scalar) requires nonzero(source.binary)
    requires nonzero(source.component) requires nonzero(output.reserve);
