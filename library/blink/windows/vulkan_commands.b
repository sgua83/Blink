module blink.windows.vulkan_commands;

struct VkCommandPoolCreateInfo { u32 kind; address next; u32 flags; u32 family; };
struct VkCommandBufferAllocateInfo { u32 kind; address next; u64 pool; u32 level; u32 count; };
struct VkCommandBufferBeginInfo { u32 kind; address next; u32 flags; address inheritance; };
struct VkDescriptorPoolSize { u32 kind; u32 count; };
struct VkDescriptorPoolCreateInfo { u32 kind; address next; u32 flags; u32 sets; u32 count; address sizes; };
struct VkMemoryBarrier { u32 kind; address next; u32 src_access; u32 dst_access; };
struct VkSubmitInfo {
    u32 kind;
    address next;
    u32 wait_count;
    address waits;
    address stages;
    u32 command_count;
    address commands;
    u32 signal_count;
    address signals;
};

Recording empty_recording() on cpu { return Recording(0u64, address(), 0u64); }

extern "C" i32 begin_recording(address command, cfn<i32,address,address> begin)
    on cpu requires nonzero(begin) {
    let info = VkCommandBufferBeginInfo(42, address(), 1, address());
    return begin(command, address_of(info));
}

extern "C" RecordingStart create_recording(address device, u32 family, u32 flags, RecordingDriver driver)
    on cpu requires nonzero(driver.create_pool) requires nonzero(driver.allocate)
    requires nonzero(driver.begin) requires nonzero(driver.destroy_pool) {
    u64 pool = 0u64;
    let config = VkCommandPoolCreateInfo(39, address(), flags, family);
    i32 status = driver.create_pool(device, address_of(config), address(), address_of(pool));
    if (status != 0) {
        return RecordingStart(empty_recording(), status, RecordingOperation::CreatePool);
    }

    address command = address();
    let allocation = VkCommandBufferAllocateInfo(40, address(), pool, 0, 1);
    status = driver.allocate(device, address_of(allocation), address_of(command));
    if (status != 0) {
        driver.destroy_pool(device, pool, address());
        return RecordingStart(empty_recording(), status, RecordingOperation::Allocate);
    }

    status = begin_recording(command, driver.begin);
    if (status != 0) {
        driver.destroy_pool(device, pool, address());
        return RecordingStart(empty_recording(), status, RecordingOperation::Begin);
    }
    return RecordingStart(Recording(pool, command, 0u64), i32(0), RecordingOperation::Begin);
}

extern "C" DescriptorStatus create_descriptor_pool(address owner, address device, DescriptorRequest request,
    cfn<i32,address,address,address,address> create) on cpu requires nonzero(request.sets) requires nonzero(create) {
    let maximum = 4294967295u64 / u64(request.sets);
    if (request.buffers > maximum || request.accelerations > maximum || request.textures > maximum) {
        return DescriptorStatus(i32(0), 1);
    }
    let buffer = VkDescriptorPoolSize(7, u32(request.buffers) * request.sets);
    let acceleration = VkDescriptorPoolSize(1000150000, u32(request.accelerations) * request.sets);
    let texture = VkDescriptorPoolSize(1, u32(request.textures) * request.sets);
    let sizes = array<VkDescriptorPoolSize,3>(
        buffer.count != 0 ? buffer : acceleration.count != 0 ? acceleration : texture,
        buffer.count != 0 && acceleration.count != 0 ? acceleration : texture,
        texture
    );
    u32 count = u32(buffer.count != 0) + u32(acceleration.count != 0) + u32(texture.count != 0);
    let info = VkDescriptorPoolCreateInfo(33, address(), 0, request.sets, count,
        count == 0 ? address() : address_of(sizes));
    u64 pool = 0u64;
    i32 status = create(device, address_of(info), address(), address_of(pool));
    if (status == 0) {
        unsafe_position<Recording>(owner).descriptors = pool;
    }
    return DescriptorStatus(status, 0);
}

extern "C" void record_memory_barrier(address command, u32 src_stage, u32 dst_stage, u32 src_access, u32 dst_access,
    cfn<void,address,u32,u32,u32,u32,address,u32,address,u32,address> barrier) on cpu requires nonzero(barrier) {
    let info = VkMemoryBarrier(46, address(), src_access, dst_access);
    barrier(command, src_stage, dst_stage, 0, 1, address_of(info), 0, address(), 0, address());
}

extern "C" i32 submit_command_batch(address queue, u64 fence, address batch, cfn<i32,address,u32,address,u64> submit)
    on cpu requires nonzero(submit) {
    if (batch == address()) { return submit(queue, 0, address(), fence); }
    let source = unsafe_position<CommandBatch>(batch);
    let info = VkSubmitInfo(4, address(), source.wait_count, source.waits, source.stages,
        u32(source.command != address()),
        source.command, source.signal_count, source.signals);
    return submit(queue, 1, address_of(info), fence);
}

extern "C" void release_recording(address owner, address device, cfn<void,address,u64,address> destroy_descriptors,
    cfn<void,address,u64,address> destroy_pool) on cpu requires nonzero(destroy_descriptors) requires nonzero(destroy_pool) {
    let recording = unsafe_position<Recording>(owner);
    unsafe_position<Recording>(owner) = empty_recording();
    if (recording.descriptors != 0u64) {
        destroy_descriptors(device, recording.descriptors, address());
    }
    if (recording.pool != 0u64) {
        destroy_pool(device, recording.pool, address());
    }
}
