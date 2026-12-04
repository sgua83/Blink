module blink.windows.vulkan_pipelines;
import blink.windows.vulkan_descriptors;

struct PipelineLayoutInput {
    TextureBindings textures;
    u64 buffers;
    u64 accelerations;
    u64 auxiliary;
    u32 push_bytes;
};
struct PipelineShader {
    address words;
    u64 word_count;
    address entry;
    u64 continuation;
    u32 has_continuation;
    u32 continuation_id;
    u32 subgroup_size;
};
struct LayoutDriver {
    cfn<i32,address,address,address,address> create_set_layout;
    cfn<i32,address,address,address,address> create_pipeline_layout;
    cfn<void,address,u64,address> destroy_set_layout;
};
struct ShaderDriver {
    cfn<i32,address,address,address,address> create_shader;
    cfn<void,address,u64,address> destroy_shader;
    cfn<i32,address,u64,u32,address,address,address> create_pipeline;
};
struct PipelineRelease {
    cfn<void,address,u64,address> destroy_pipeline;
    cfn<void,address,u64,address> destroy_pipeline_layout;
    cfn<void,address,u64,address> destroy_set_layout;
};
enum PipelineFailure:u32 {
    None = 0; HostMemory = 1; SetLayout = 2; Layout = 3; Shader = 4; Pipeline = 5;
};
struct PipelineLayoutResult {
    address owner;
    u64 set_layout;
    u64 layout;
    PipelineFailure failure;
    i32 status;
};
struct PipelineResult { u64 pipeline; PipelineFailure failure; i32 status; };

extern "C" PipelineLayoutResult create_pipeline_layout(address device, PipelineLayoutInput input, LayoutDriver driver)
    on cpu requires nonzero(driver.create_set_layout) requires nonzero(driver.create_pipeline_layout)
    requires nonzero(driver.destroy_set_layout) requires nonzero(input.textures.elements);
extern "C" PipelineResult create_pipeline(address owner, PipelineShader shader, ShaderDriver driver)
    on cpu requires nonzero(driver.create_shader) requires nonzero(driver.destroy_shader)
    requires nonzero(driver.create_pipeline);
extern "C" void release_pipelines(address owner, PipelineRelease release) on cpu
    requires nonzero(release.destroy_pipeline) requires nonzero(release.destroy_pipeline_layout)
    requires nonzero(release.destroy_set_layout);

