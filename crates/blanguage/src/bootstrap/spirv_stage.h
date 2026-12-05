module bootstrap.spirv_stage;
import bootstrap.spirv_envelope;
import spirv.scan_roles;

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
    cfn<void,address,ShaderPass,StageKernelSlot> prepare;
    cfn<StageShaderResult,address,StageEntryRequest,StageKernelSlot,TextureSampling> emit;
    cfn<void,address,usize> texture;
    cfn<void,address,address,u32,StageFinishName> complete;
};
extern "C" void emit_stage_product(StageEntryInput input, StageEntrySink sink) on cpu
    requires nonzero(sink.prepare) requires nonzero(sink.emit)
    requires nonzero(sink.texture) requires nonzero(sink.complete)
    requires nonzero(input.shape.width) requires nonzero(input.textures.declaration);
