module blink.windows.vulkan_buffers;

struct BufferPool { address first; address last; };
struct BufferRange { address block; u64 offset; u64 bytes; };
struct BufferMemoryInfo { u64 memory; u64 allocation_bytes; u32 memory_type; u32 properties; u32 heap; };
struct MemoryHeapBudgetRow { u32 device_local; u64 size; u64 budget; u64 usage; };
struct MemoryHeapInfo { u32 properties; u32 index; u64 size; };
struct BufferRequest { u64 bytes; u64 alignment; u64 limit; u32 limited; u32 usage; u32 properties; };
enum BufferFailure : u32 { None = 0; Limit = 1; Buffer = 2; MemoryType = 3; Allocate = 4; Map = 5; Bind = 6; };
struct BufferStart {
    u64 buffer;
    u64 size;
    BufferRange range;
    BufferFailure failure;
    i32 status;
    u32 memory_type;
    u64 allocation_bytes;
    MemoryHeapInfo heap;
};

struct BufferRelease {
    cfn<void,address,u64,address> destroy_buffer;
    cfn<void,address,u64,address> free_memory;
    cfn<void,address,u64> unmap;
};
struct BufferDriver {
    cfn<i32,address,address,address,address> create_buffer;
    cfn<void,address,address,address> requirements;
    cfn<i32,address,address,address,address> allocate;
    cfn<i32,address,u64,u64,u64,u32,address> map;
    cfn<i32,address,u64,u64,u64> bind;
    BufferRelease release;
};

extern "C" BufferStart create_buffer(address pool, address device, BufferRequest request,
    address memory, BufferDriver driver) on cpu requires nonzero(driver.create_buffer)
    requires nonzero(driver.requirements) requires nonzero(driver.allocate) requires nonzero(driver.map)
    requires nonzero(driver.bind) requires nonzero(driver.release.destroy_buffer)
    requires nonzero(driver.release.free_memory) requires nonzero(driver.release.unmap);
extern "C" BufferMemoryInfo buffer_memory_info(address range, address memory) on cpu;
extern "C" address buffer_mapping(address range) on cpu;
extern "C" u32 memory_heap_budget(address physical, cfn<void,address,address> query, address rows) on cpu
    requires nonzero(query);
extern "C" u64 buffer_device_address(address device, u64 buffer, cfn<u64,address,address> address_for)
    on cpu requires nonzero(address_for);
extern "C" void release_buffer(address pool, address device, u64 buffer, address range, BufferRelease release)
    on cpu requires nonzero(release.destroy_buffer) requires nonzero(release.free_memory) requires nonzero(release.unmap);

struct TypeChoice { u32 index; bool found; };
struct VkMemoryRequirements { u64 size; u64 alignment; u32 types; };
struct VkMemoryAllocateInfo { u32 kind; address next; u64 bytes; u32 type_index; };

// The logical device owns the Vulkan memory properties until its final consumer.
extern "C" address capture_device_memory(address physical,cfn<void,address,address> query) on cpu requires nonzero(query);
extern "C" void release_device_memory(address memory) on cpu;
extern "C" TypeChoice select_memory_type(address memory,u32 mask,u32 properties,bool prefer_cache) on cpu;

extern "C" void copy_buffer_region(address commands,
    cfn<void,address,u64,u64,u32,address> copy_fn,
    u64 src, u64 dst, u64 src_offset, u64 dst_offset, u64 size) on cpu
    requires nonzero(copy_fn);
