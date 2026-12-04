module blink.windows.vulkan_descriptors;

struct TextureBindings {
    address entries;
    u64 count;
    cfn<u32,address,u64> elements;
};

struct DescriptorInputs {
    address buffers;
    u64 buffer_count;
    address accelerations;
    u64 acceleration_count;
    address images;
    TextureBindings textures;
};
struct DescriptorSlots { u64 indirect; u64 selection; u64 scan_source; };
struct DescriptorScratch { address auxiliary; address indirect; address selection; address scan_source; };
struct DescriptorDriver {
    cfn<i32,address,address,address> allocate;
    cfn<void,address,u32,address,u32,address> update;
};
enum DescriptorStep : u32 { Single = 0; Capture = 1; Reuse = 2; };

extern "C" address create_descriptor_writer(address device, u64 pool, u64 layout,
    DescriptorInputs inputs, DescriptorSlots slots) on cpu requires nonzero(inputs.textures.elements);
extern "C" void descriptor_step(address owner, DescriptorStep step) on cpu;
extern "C" i32 write_descriptor_set(address owner, address replacements, u64 replacement_count,
    DescriptorScratch scratch, DescriptorDriver driver, address output) on cpu
    requires nonzero(driver.allocate) requires nonzero(driver.update);
extern "C" void release_descriptor_writer(address owner) on cpu;

