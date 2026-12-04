module blink.windows.vulkan_images;

enum ImageFormat:u32 {
    Rgba32Float = 0; Rgba8Unorm = 1; Rgba8Srgb = 2; R8Unorm = 3;
    Rg16Unorm = 4; Rgb10A2Unorm = 5; R11G11B10Float = 6; R16Float = 7;
};
enum ImageUsage:u32 { Sampled = 0; SampledStorage = 1; };
struct ImageExtent { u32 width; u32 height; u32 depth; };
struct ImageRequest {
    ImageExtent extent;
    u32 dimensions;
    ImageFormat format;
    u32 mips;
    u32 repeat_axes;
    ImageUsage usage;
};
struct ImageMemoryTypes { address records; u32 count; };
struct ImageStorage { u64 image; u64 memory; u64 bytes; };
struct ImageSampling { u64 view; u64 sampler; u32 slot; };
struct SamplerSlot { u64 sampler; u64 users; };
struct SampledViewRequest {
    u64 image;
    u32 dimensions;
    ImageFormat format;
    u32 base_mip;
    u32 mips;
    u32 repeat_axes;
};
struct SampledViewDriver {
    cfn<i32,address,address,address,address> create_view;
    cfn<i32,address,address,address,address> create_sampler;
    cfn<void,address,u64,address> destroy_view;
};

struct ImageRelease {
    cfn<void,address,u64,address> destroy;
    cfn<void,address,u64,address> free;
};
struct SamplingRelease {
    cfn<void,address,u64,address> destroy_view;
    cfn<void,address,u64,address> destroy_sampler;
};
struct ImageDriver {
    cfn<void,address,u32,address> format_properties;
    cfn<i32,address,u32,u32,u32,u32,u32,address> image_properties;
    cfn<i32,address,address,address,address> create_image;
    cfn<void,address,u64,address> memory_requirements;
    cfn<i32,address,address,address,address> allocate;
    cfn<i32,address,u64,u64,u64> bind;
    cfn<i32,address,address,address,address> create_view;
    cfn<i32,address,address,address,address> create_sampler;
    ImageRelease image_release;
    SamplingRelease sampling_release;
};
enum ImageFailure:u32 {
    None = 0; Features = 1; Properties = 2; Limits = 3; Image = 4;
    MemoryType = 5; Allocate = 6; Bind = 7; View = 8; Sampler = 9;
};
struct ImageStart {
    ImageStorage storage;
    ImageSampling sampling;
    ImageFailure failure;
    i32 status;
};

struct SampledViewStart { ImageSampling sampling; ImageFailure failure; i32 status; };

extern "C" SampledViewStart create_sampled_view(address device, address samplers, SampledViewRequest request,
    SampledViewDriver driver) on cpu
    requires nonzero(driver.create_view) requires nonzero(driver.create_sampler)
    requires nonzero(driver.destroy_view);

extern "C" ImageStart create_image(address physical, address device, address samplers, ImageRequest request,
    ImageMemoryTypes memory, ImageDriver driver) on cpu
    requires nonzero(driver.format_properties) requires nonzero(driver.image_properties)
    requires nonzero(driver.create_image) requires nonzero(driver.memory_requirements)
    requires nonzero(driver.allocate) requires nonzero(driver.bind)
    requires nonzero(driver.create_view) requires nonzero(driver.create_sampler)
    requires nonzero(driver.image_release.destroy) requires nonzero(driver.image_release.free)
    requires nonzero(driver.sampling_release.destroy_view) requires nonzero(driver.sampling_release.destroy_sampler);
extern "C" void release_image_storage(address device, ImageStorage storage, ImageRelease release) on cpu
    requires nonzero(release.destroy) requires nonzero(release.free);
extern "C" void release_image_sampling(address device, address samplers, ImageSampling sampling,
    SamplingRelease release) on cpu requires nonzero(release.destroy_view) requires nonzero(release.destroy_sampler);

