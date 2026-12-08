module blink.windows.vulkan_device_admission;

struct ProgramShape {
    u64 stages; u64 buffers; u64 auxiliary; address source; u64 textures; u64 accelerations;
    u32 uniforms;
};
struct StageShape { u32 width; u64 shared_bytes; };
enum TextureKind:u32 { Sampled2D=2; Sampled3D=3; Storage2D=4; };
struct TextureShape { u32 elements; TextureKind kind; };
struct DeviceDemand {
    u64 sampled_images; u64 storage_images; u64 storage; u64 resources; u64 accelerations; u64 shared_bytes;
    u32 uniforms; u32 workgroup_width;
};
struct Limits {
    u32 api_version; u32 push_constants; u32 stage_samplers; u32 stage_sampled_images;
    u32 set_samplers; u32 set_sampled_images; u32 stage_storage_images; u32 set_storage_images;
    u32 stage_storage; u32 set_storage;
    u32 stage_resources; u32 invocations; u32 workgroup_width; u32 shared_bytes;
};
struct RequiredFeatures {
    u32 atomic64; u32 shared_atomic64; u32 integer8; u32 integer16;
    u32 subgroup_extended; u32 texture_indexing; u32 reconvergence;
    u32 preserve32; u32 preserve64; u32 subgroup_operations; u32 sorting; u32 ray_query;
    u32 position_fetch; u32 float64;
};
struct DriverFeatures {
    u32 buffer_atomics; u32 shared_atomics; u32 shader_int8; u32 storage8;
    u32 shader_int16; u32 storage16; u32 subgroup_extended; u32 texture_indexing;
    u32 reconvergence;
};
struct DriverProperties {
    u32 denorm32; u32 signed_zero32; u32 denorm64; u32 signed_zero64;
    u32 subgroup_stages; u32 subgroup_operations; u32 size_control; u32 full_subgroups;
    u32 subgroup_minimum; u32 subgroup_maximum; u32 subgroup_groups; u32 size_control_stages;
    u32 device_address; u32 shader_int64; u32 acceleration; u32 ray_query;
    u32 position_fetch; u32 shader_float64; u32 stage_accelerations; u32 set_accelerations;
};
enum Rejection:u32 {
    Ready=0; Version=1; PushConstants=2; Textures=3; Storage=4; Resources=5; Workgroup=6; SharedMemory=7;
    BufferAtomics=8; SharedAtomics=9; Integer8=10; Integer16=11; SubgroupExtended=12;
    TextureIndexing=13; Reconvergence=14; Preserve32=15; Preserve64=16; SubgroupOperations=17;
    Sorting=18; DeviceAddress=19; RayQuery=20; PositionFetch=21; Float64=22; Accelerations=23; StorageImages=24;
};
struct PropertyAdmission { u32 subgroup; u32 preserve32; u32 preserve64; Rejection rejection; };
struct QueueFamily { u32 index; u32 timestamp_bits; u32 found; u32 allocation_failed; };

extern "C" DeviceDemand program_demand(address context,cfn<ProgramShape,address> next,
    cfn<StageShape,address,u64> stage,cfn<TextureShape,address,u64> texture) on cpu
    requires nonzero(next) requires nonzero(stage) requires nonzero(texture);
extern "C" Rejection reject_limits(DeviceDemand demand,Limits limits) on cpu;
extern "C" void write_rejection(Rejection rejection, DeviceDemand demand, Limits limits,
    u32 requested_subgroup, u32 actual_subgroup, u32 stage_accelerations, u32 set_accelerations,
    address context, cfn<void,address,address,u64> emit) on cpu requires nonzero(emit);
extern "C" Rejection reject_features(RequiredFeatures need,DriverFeatures actual) on cpu;
extern "C" PropertyAdmission device_properties(RequiredFeatures need,DriverProperties actual,u64 accelerations) on cpu;
extern "C" QueueFamily compute_queue(address physical,cfn<void,address,address,address> enumerate) on cpu
    requires nonzero(enumerate);
