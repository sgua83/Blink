module blink.windows.vulkan_images;

const u32 SAMPLED_TRANSFER_USAGE = 7;
const u32 SAMPLED_TRANSFER_FEATURES = 0xd001;
const u32 STORAGE_USAGE = 8;
const u32 STORAGE_FEATURE = 2;
const u32 SAMPLE_COUNT_ONE = 1;

struct VkFormatProperties { u32 linear; u32 optimal; u32 buffer; };
struct VkImageFormatProperties { ImageExtent extent; u32 mips; u32 layers; u32 samples; u64 bytes; };
struct VkImageCreateInfo {
    u32 kind;
    address next;
    u32 flags;
    u32 image_type;
    u32 format;
    ImageExtent extent;
    u32 mips;
    u32 layers;
    u32 samples;
    u32 tiling;
    u32 usage;
    u32 sharing;
    u32 family_count;
    address families;
    u32 initial_layout;
};
struct VkMemoryRequirements { u64 bytes; u64 alignment; u32 types; };
struct VkMemoryType { u32 flags; u32 heap; };
struct VkMemoryAllocateInfo { u32 kind; address next; u64 size; u32 type_index; };
struct VkComponentMapping { u32 red; u32 green; u32 blue; u32 alpha; };
struct VkImageSubresourceRange { u32 aspect; u32 base_mip; u32 mips; u32 base_layer; u32 layers; };
struct VkImageViewCreateInfo {
    u32 kind;
    address next;
    u32 flags;
    u64 image;
    u32 view_type;
    u32 format;
    VkComponentMapping mapping;
    VkImageSubresourceRange range;
};
struct VkSamplerCreateInfo {
    u32 kind;
    address next;
    u32 flags;
    u32 magnify;
    u32 minify;
    u32 mipmap;
    u32 mode_u;
    u32 mode_v;
    u32 mode_w;
    f32 mip_bias;
    u32 anisotropy;
    f32 max_anisotropy;
    u32 compare;
    u32 comparison;
    f32 min_lod;
    f32 max_lod;
    u32 border;
    u32 unnormalized;
};

u32 vulkan_format(ImageFormat format) on cpu {
    if (format == ImageFormat::Rgba32Float) { return 109; }
    if (format == ImageFormat::Rgba8Unorm) { return 37; }
    if (format == ImageFormat::Rgba8Srgb) { return 43; }
    if (format == ImageFormat::R8Unorm) { return 9; }
    if (format == ImageFormat::Rg16Unorm) { return 77; }
    if (format == ImageFormat::Rgb10A2Unorm) { return 64; }
    if (format == ImageFormat::R11G11B10Float) { return 122; }
    return 76;
}

bool fits(ImageExtent request, ImageExtent limit) on cpu {
    return request.width <= limit.width && request.height <= limit.height && request.depth <= limit.depth;
}

u32 image_memory_type(ImageMemoryTypes memory, u32 candidates) on cpu {
    u32 index = 0;
    while (index < memory.count) {
        let slot = unsafe_address(address_bits(memory.records) + u64(index) * size_of<VkMemoryType>());
        let flags = unsafe_position<VkMemoryType>(slot).flags;
        if ((candidates & (1 << index)) != 0 && (flags & 1) != 0) { return index; }
        index += 1;
    }
    return memory.count;
}

address sampler_slot(address samplers, u32 slot) on cpu {
    return unsafe_address(address_bits(samplers) + u64(slot) * size_of<SamplerSlot>());
}

u32 sampler_mode(u32 slot, u32 axis) on cpu { return (slot & (1 << axis)) == 0 ? 2 : 0; }

i32 retain_sampler(address samplers, address device, u32 slot, address result,
    cfn<i32,address,address,address,address> create) on cpu requires nonzero(create) {
    let position = sampler_slot(samplers, slot);
    let saved = unsafe_position<SamplerSlot>(position);
    if (saved.users != 0u64) {
        unsafe_position<SamplerSlot>(position).users += 1u64;
        unsafe_position<u64>(result) = saved.sampler;
        return i32(0);
    }
    let request = VkSamplerCreateInfo(31, address(), 0, 1, 1, 1,
        sampler_mode(slot, 0), sampler_mode(slot, 1), sampler_mode(slot, 2),
        0.0, 0, 1.0, 0, 7, 0.0, 1000.0, 0, 0);
    let status = create(device, address_of(request), address(), result);
    if (status == 0) {
        unsafe_position<SamplerSlot>(position) = SamplerSlot(unsafe_position<u64>(result), 1u64);
    }
    return status;
}

extern "C" SampledViewStart create_sampled_view(address device, address samplers, SampledViewRequest request,
    SampledViewDriver driver) on cpu
    requires nonzero(driver.create_view) requires nonzero(driver.create_sampler)
    requires nonzero(driver.destroy_view) {
    let info = VkImageViewCreateInfo(15, address(), 0, request.image, request.dimensions - 1,
        vulkan_format(request.format), VkComponentMapping(0, 0, 0, 0),
        VkImageSubresourceRange(1, request.base_mip, request.mips, 0, 1));
    u64 view = 0u64;
    i32 status = driver.create_view(device, address_of(info), address(), address_of(view));
    if (status != 0) {
        return SampledViewStart(ImageSampling(0u64, 0u64, 0), ImageFailure::View, status);
    }
    u64 sampler = 0u64;
    status = retain_sampler(samplers, device, request.repeat_axes, address_of(sampler), driver.create_sampler);
    if (status != 0) {
        driver.destroy_view(device, view, address());
        return SampledViewStart(ImageSampling(0u64, 0u64, 0), ImageFailure::Sampler, status);
    }
    return SampledViewStart(ImageSampling(view, sampler, request.repeat_axes), ImageFailure::None, i32(0));
}

ImageStart image_error(ImageFailure failure, i32 status) on cpu {
    return ImageStart(ImageStorage(0u64, 0u64, 0u64), ImageSampling(0u64, 0u64, 0), failure, status);
}

extern "C" ImageStart create_image(address physical, address device, address samplers, ImageRequest request,
    ImageMemoryTypes memory, ImageDriver driver) on cpu
    requires nonzero(driver.format_properties) requires nonzero(driver.image_properties)
    requires nonzero(driver.create_image) requires nonzero(driver.memory_requirements)
    requires nonzero(driver.allocate) requires nonzero(driver.bind)
    requires nonzero(driver.create_view) requires nonzero(driver.create_sampler)
    requires nonzero(driver.image_release.destroy) requires nonzero(driver.image_release.free)
    requires nonzero(driver.sampling_release.destroy_view) requires nonzero(driver.sampling_release.destroy_sampler) {
    let format = vulkan_format(request.format);
    let image_type = request.dimensions - 1;
    let sampled_storage = request.usage == ImageUsage::SampledStorage;
    let usage = SAMPLED_TRANSFER_USAGE | (sampled_storage ? STORAGE_USAGE : 0);
    let features = SAMPLED_TRANSFER_FEATURES | (sampled_storage ? STORAGE_FEATURE : 0);
    VkFormatProperties format_properties = VkFormatProperties(0, 0, 0);
    driver.format_properties(physical, format, address_of(format_properties));
    if ((format_properties.optimal & features) != features) {
        return image_error(ImageFailure::Features, i32(0));
    }
    VkImageFormatProperties supported = VkImageFormatProperties(ImageExtent(0, 0, 0), 0, 0, 0, 0u64);
    i32 status = driver.image_properties(physical, format, image_type, 0, usage, 0, address_of(supported));
    if (status != 0) { return image_error(ImageFailure::Properties, status); }
    if (!fits(request.extent, supported.extent) || request.mips > supported.mips ||
        (supported.samples & SAMPLE_COUNT_ONE) == 0) {
        return image_error(ImageFailure::Limits, i32(0));
    }

    let image_info = VkImageCreateInfo(14, address(), 0, image_type, format, request.extent, request.mips, 1,
        SAMPLE_COUNT_ONE, 0, usage, 0, 0, address(), 0);
    u64 image = 0u64;
    status = driver.create_image(device, address_of(image_info), address(), address_of(image));
    if (status != 0) { return image_error(ImageFailure::Image, status); }

    VkMemoryRequirements requirements = VkMemoryRequirements(0u64, 0u64, 0);
    driver.memory_requirements(device, image, address_of(requirements));
    let memory_type = image_memory_type(memory, requirements.types);
    if (memory_type == memory.count) {
        driver.image_release.destroy(device, image, address());
        return image_error(ImageFailure::MemoryType, i32(0));
    }
    let allocation = VkMemoryAllocateInfo(5, address(), requirements.bytes, memory_type);
    u64 image_memory = 0u64;
    status = driver.allocate(device, address_of(allocation), address(), address_of(image_memory));
    if (status != 0) {
        driver.image_release.destroy(device, image, address());
        return image_error(ImageFailure::Allocate, status);
    }
    let storage = ImageStorage(image, image_memory, requirements.bytes);
    status = driver.bind(device, image, image_memory, 0u64);
    if (status != 0) {
        release_image_storage(device, storage, driver.image_release);
        return image_error(ImageFailure::Bind, status);
    }

    let sampled = create_sampled_view(device, samplers,
        SampledViewRequest(image, request.dimensions, request.format, 0, request.mips, request.repeat_axes),
        SampledViewDriver(driver.create_view, driver.create_sampler, driver.sampling_release.destroy_view));
    if (sampled.failure != ImageFailure::None) {
        release_image_storage(device, storage, driver.image_release);
        return image_error(sampled.failure, sampled.status);
    }
    return ImageStart(storage, sampled.sampling, ImageFailure::None, i32(0));
}

extern "C" void release_image_storage(address device, ImageStorage storage, ImageRelease release) on cpu
    requires nonzero(release.destroy) requires nonzero(release.free) {
    release.destroy(device, storage.image, address());
    release.free(device, storage.memory, address());
}

extern "C" void release_image_sampling(address device, address samplers, ImageSampling sampling,
    SamplingRelease release) on cpu requires nonzero(release.destroy_view) requires nonzero(release.destroy_sampler) {
    release.destroy_view(device, sampling.view, address());
    let position = sampler_slot(samplers, sampling.slot);
    unsafe_position<SamplerSlot>(position).users -= 1u64;
    if (unsafe_position<SamplerSlot>(position).users == 0u64) {
        release.destroy_sampler(device, sampling.sampler, address());
        unsafe_position<SamplerSlot>(position).sampler = 0u64;
    }
}

