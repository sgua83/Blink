module blink.windows.vulkan_commands;

struct Recording { u64 pool; address command; u64 descriptors; };
enum RecordingOperation : u32 { CreatePool = 0; Allocate = 1; Begin = 2; };
struct RecordingStart { Recording recording; i32 status; RecordingOperation operation; };
struct RecordingDriver {
    cfn<i32,address,address,address,address> create_pool;
    cfn<i32,address,address,address> allocate;
    cfn<i32,address,address> begin;
    cfn<void,address,u64,address> destroy_pool;
};
struct DescriptorRequest { u64 buffers; u64 accelerations; u64 textures; u32 sets; };
struct DescriptorStatus { i32 driver; u32 overflow; };
struct CommandBatch { address command; address waits; address stages; address signals; u32 wait_count; u32 signal_count; };

extern "C" RecordingStart create_recording(address device, u32 family, u32 flags, RecordingDriver driver)
    on cpu requires nonzero(driver.create_pool) requires nonzero(driver.allocate)
    requires nonzero(driver.begin) requires nonzero(driver.destroy_pool);
extern "C" i32 begin_recording(address command, cfn<i32,address,address> begin)
    on cpu requires nonzero(begin);
extern "C" DescriptorStatus create_descriptor_pool(address owner, address device, DescriptorRequest request,
    cfn<i32,address,address,address,address> create) on cpu requires nonzero(request.sets) requires nonzero(create);
extern "C" void record_memory_barrier(address command, u32 src_stage, u32 dst_stage, u32 src_access, u32 dst_access,
    cfn<void,address,u32,u32,u32,u32,address,u32,address,u32,address> barrier) on cpu requires nonzero(barrier);
extern "C" i32 submit_command_batch(address queue, u64 fence, address batch, cfn<i32,address,u32,address,u64> submit)
    on cpu requires nonzero(submit);
extern "C" void release_recording(address owner, address device, cfn<void,address,u64,address> destroy_descriptors,
    cfn<void,address,u64,address> destroy_pool) on cpu requires nonzero(destroy_descriptors) requires nonzero(destroy_pool);
