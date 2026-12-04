module blink.windows.vulkan_device_admission;
import blink.windows.native_rows;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,u64 bytes) on cpu from "KERNEL32.dll";

const u32 VULKAN_1_2 = (1 << 22) | (2 << 12);
const u32 COMPUTE_QUEUE = 2;
const u32 COMPUTE_STAGE = 0x20;

struct VkQueueFamilyProperties {
    u32 flags; u32 count; u32 timestamp_bits; u32 transfer_x; u32 transfer_y; u32 transfer_z;
};

extern "C" DeviceDemand program_demand(address context,cfn<ProgramShape,address> next,
    cfn<StageShape,address,u64> stage) on cpu requires nonzero(next) requires nonzero(stage)
{
    DeviceDemand demand=DeviceDemand(0u64,0u64,0u64,0u64,0u64,0u64,0,0);
    while (true) {
        ProgramShape shape=next(context);
        if (shape.present == 0) { return demand; }
        if (shape.stages == 0u64) { continue; }
        let storage=shape.buffers+shape.auxiliary;
        let resources=storage+shape.sampled_images+shape.storage_images;
        if (shape.uniforms > demand.uniforms) { demand.uniforms=shape.uniforms; }
        if (shape.sampled_images > demand.sampled_images) { demand.sampled_images=shape.sampled_images; }
        if (shape.storage_images > demand.storage_images) { demand.storage_images=shape.storage_images; }
        if (storage > demand.storage) { demand.storage=storage; }
        if (resources > demand.resources) { demand.resources=resources; }
        if (shape.accelerations > demand.accelerations) { demand.accelerations=shape.accelerations; }
        u64 index=0u64;
        while (index < shape.stages) {
            let actual=stage(context,index);
            if (actual.width > demand.workgroup_width) { demand.workgroup_width=actual.width; }
            if (actual.shared_bytes > demand.shared_bytes) { demand.shared_bytes=actual.shared_bytes; }
            index+=1u64;
        }
    }
}

extern "C" Rejection reject_limits(DeviceDemand demand,Limits limits) on cpu {
    if (limits.api_version < VULKAN_1_2) { return Rejection::Version; }
    if (demand.uniforms > limits.push_constants) { return Rejection::PushConstants; }
    if (demand.sampled_images > u64(limits.stage_samplers) || demand.sampled_images > u64(limits.stage_sampled_images)
        || demand.sampled_images > u64(limits.set_samplers) || demand.sampled_images > u64(limits.set_sampled_images)) {
        return Rejection::Textures;
    }
    if (demand.storage_images > u64(limits.stage_storage_images) || demand.storage_images > u64(limits.set_storage_images)) {
        return Rejection::StorageImages;
    }
    if (demand.storage > u64(limits.stage_storage) || demand.storage > u64(limits.set_storage)) { return Rejection::Storage; }
    if (demand.resources > u64(limits.stage_resources)) { return Rejection::Resources; }
    if (demand.workgroup_width > limits.invocations || demand.workgroup_width > limits.workgroup_width) {
        return Rejection::Workgroup;
    }
    if (demand.shared_bytes > u64(limits.shared_bytes)) { return Rejection::SharedMemory; }
    return Rejection::Ready;
}

extern "C" Rejection reject_features(RequiredFeatures need,DriverFeatures actual) on cpu {
    if (need.atomic64 != 0 && actual.buffer_atomics == 0) { return Rejection::BufferAtomics; }
    if (need.shared_atomic64 != 0 && actual.shared_atomics == 0) { return Rejection::SharedAtomics; }
    if (need.integer8 != 0 && (actual.shader_int8 == 0 || actual.storage8 == 0)) { return Rejection::Integer8; }
    if (need.integer16 != 0 && (actual.shader_int16 == 0 || actual.storage16 == 0)) { return Rejection::Integer16; }
    if (need.subgroup_extended != 0 && actual.subgroup_extended == 0) { return Rejection::SubgroupExtended; }
    if (need.texture_indexing != 0 && actual.texture_indexing == 0) { return Rejection::TextureIndexing; }
    if (need.reconvergence != 0 && actual.reconvergence == 0) { return Rejection::Reconvergence; }
    return Rejection::Ready;
}

Rejection reject_properties(RequiredFeatures need,DriverProperties actual,u64 accelerations,
    u32 subgroup,u32 preserve32,u32 preserve64) on cpu
{
    if (need.preserve32 != 0 && preserve32 == 0) { return Rejection::Preserve32; }
    if (need.preserve64 != 0 && preserve64 == 0) { return Rejection::Preserve64; }
    if ((subgroup & need.subgroup_operations) != need.subgroup_operations) { return Rejection::SubgroupOperations; }
    if (need.sorting != 0 && (actual.size_control == 0 || actual.full_subgroups == 0
        || actual.subgroup_minimum > 32 || actual.subgroup_maximum < 32 || actual.subgroup_groups < 2
        || (actual.size_control_stages & COMPUTE_STAGE) == 0 || (actual.subgroup_stages & COMPUTE_STAGE) == 0
        || (actual.subgroup_operations & 9) != 9)) { return Rejection::Sorting; }
    if (actual.device_address == 0 || actual.shader_int64 == 0) { return Rejection::DeviceAddress; }
    if (need.ray_query != 0 && (actual.acceleration == 0 || actual.ray_query == 0)) { return Rejection::RayQuery; }
    if (need.position_fetch != 0 && actual.position_fetch == 0) { return Rejection::PositionFetch; }
    if (need.float64 != 0 && actual.shader_float64 == 0) { return Rejection::Float64; }
    if (accelerations > u64(actual.stage_accelerations) || accelerations > u64(actual.set_accelerations)) {
        return Rejection::Accelerations;
    }
    return Rejection::Ready;
}

extern "C" PropertyAdmission device_properties(RequiredFeatures need,DriverProperties actual,u64 accelerations) on cpu {
    let subgroup=(actual.subgroup_stages & COMPUTE_STAGE) != 0 ? actual.subgroup_operations : 0;
    let preserve32=u32(actual.denorm32 != 0 && actual.signed_zero32 != 0);
    let preserve64=u32(actual.denorm64 != 0 && actual.signed_zero64 != 0);
    return PropertyAdmission(subgroup,preserve32,preserve64,
        reject_properties(need,actual,accelerations,subgroup,preserve32,preserve64));
}

extern "C" QueueFamily compute_queue(address physical,cfn<void,address,address,address> enumerate) on cpu
    requires nonzero(enumerate)
{
    u32 count=0;
    enumerate(physical,address_of(count),address());
    if (count == 0) { return QueueFamily(0,0,0,0); }
    let data=HeapAlloc(GetProcessHeap(),0,u64(count)*size_of<VkQueueFamilyProperties>());
    if (data == address()) { return QueueFamily(0,0,0,1); }
    enumerate(physical,address_of(count),data);
    QueueFamily selected=QueueFamily(0,0,0,0);
    u32 index=0;
    while (index < count) {
        let family=unsafe_position<VkQueueFamilyProperties>(unsafe_address(address_bits(data)+u64(index)*size_of<VkQueueFamilyProperties>()));
        if ((family.flags & COMPUTE_QUEUE) != 0 && family.count != 0) {
            selected=QueueFamily(index,family.timestamp_bits,1,0);
            break;
        }
        index+=1;
    }
    free_bytes(data);
    return selected;
}
