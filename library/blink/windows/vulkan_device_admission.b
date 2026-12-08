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
    cfn<StageShape,address,u64> stage,cfn<TextureShape,address,u64> texture) on cpu
    requires nonzero(next) requires nonzero(stage) requires nonzero(texture)
{
    DeviceDemand demand=DeviceDemand(0u64,0u64,0u64,0u64,0u64,0u64,0,0);
    while (true) {
        ProgramShape shape=next(context);
        if (shape.source == address()) { return demand; }
        if (shape.stages == 0u64) { continue; }
        u64 sampled_images = 0u64;
        u64 storage_images = 0u64;
        u64 texture_index = 0u64;
        while (texture_index < shape.textures) {
            let binding = texture(shape.source, texture_index);
            if (binding.kind == TextureKind::Storage2D) {
                storage_images += u64(binding.elements);
            } else {
                sampled_images += u64(binding.elements);
            }
            texture_index += 1u64;
        }
        let storage=shape.buffers+shape.auxiliary;
        let resources=storage+sampled_images+storage_images;
        if (shape.uniforms > demand.uniforms) { demand.uniforms=shape.uniforms; }
        if (sampled_images > demand.sampled_images) { demand.sampled_images=sampled_images; }
        if (storage_images > demand.storage_images) { demand.storage_images=storage_images; }
        if (storage > demand.storage) { demand.storage=storage; }
        if (resources > demand.resources) { demand.resources=resources; }
        if (shape.accelerations > demand.accelerations) { demand.accelerations=shape.accelerations; }
        u64 index=0u64;
        while (index < shape.stages) {
            let actual=stage(shape.source,index);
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

// NUL-delimited messages follow Rejection's numeric declaration order.
const array<u8,1771> REJECTION_MESSAGES =
    "\0目标 GPU 需要 Vulkan 1.2\0程序推送常量需要@字节，maxPushConstantsSize为@\0采样图像描述符需要@项，maxPerStageDescriptorSamplers=@，maxPerStageDescriptorSampledImages=@，maxDescriptorSetSamplers=@，maxDescriptorSetSampledImages=@\0storage描述符需要@项，maxPerStageDescriptorStorageBuffers=@，maxDescriptorSetStorageBuffers=@\0程序compute stage资源需要@项，maxPerStageResources为@\0程序工作组需要@个调用，maxComputeWorkGroupInvocations=@，maxComputeWorkGroupSize[0]=@\0程序共享内存需要@字节，maxComputeSharedMemorySize为@\064位dataset原子需要shaderBufferInt64Atomics，目标GPU不支持\064位tile原子需要shaderSharedInt64Atomics，目标GPU不支持\0程序需要shaderInt8与storageBuffer8BitAccess，目标GPU不支持\0程序需要shaderInt16与storageBuffer16BitAccess，目标GPU不支持\0subgroup扩展类型需要设备支持shaderSubgroupExtendedTypes\0纹理资源数组需要 sampled-image 非一致下标能力\0append 需要 shaderMaximalReconvergence，以保证分歧路径的活动集合合并预留\0f32运算需要DenormPreserve与SignedZeroInfNanPreserve\0f64运算需要DenormPreserve与SignedZeroInfNanPreserve\0compute subgroup操作需要0x#，实际0x#\0稳定键排序需要 compute ballot、32 lane subgroup 与 full subgroup 能力\0目标 GPU 需要 bufferDeviceAddress 和 shaderInt64\0程序需要 accelerationStructure 与 rayQuery，目标设备不支持\0程序读取命中顶点，需要 rayTracingPositionFetch\0程序需要 shaderFloat64，目标 GPU 不支持\0AS绑定需要@项，maxPerStageDescriptorAccelerationStructures=@，maxDescriptorSetAccelerationStructures=@\0存储图像描述符需要@项，maxPerStageDescriptorStorageImages=@，maxDescriptorSetStorageImages=@\0";

array<u64,5> rejection_values(Rejection rejection, DeviceDemand demand, Limits limits,
    u32 requested_subgroup, u32 actual_subgroup, u32 stage_accelerations, u32 set_accelerations) on cpu {
    if (rejection == Rejection::PushConstants) {
        return array<u64,5>(u64(demand.uniforms), u64(limits.push_constants), 0u64, 0u64, 0u64);
    }
    if (rejection == Rejection::Textures) {
        return array<u64,5>(u64(demand.sampled_images), u64(limits.stage_samplers), u64(limits.stage_sampled_images), u64(limits.set_samplers), u64(limits.set_sampled_images));
    }
    if (rejection == Rejection::StorageImages) {
        return array<u64,5>(u64(demand.storage_images), u64(limits.stage_storage_images), u64(limits.set_storage_images), 0u64, 0u64);
    }
    if (rejection == Rejection::Storage) {
        return array<u64,5>(u64(demand.storage), u64(limits.stage_storage), u64(limits.set_storage), 0u64, 0u64);
    }
    if (rejection == Rejection::Resources) {
        return array<u64,5>(u64(demand.resources), u64(limits.stage_resources), 0u64, 0u64, 0u64);
    }
    if (rejection == Rejection::Workgroup) {
        return array<u64,5>(u64(demand.workgroup_width), u64(limits.invocations), u64(limits.workgroup_width), 0u64, 0u64);
    }
    if (rejection == Rejection::SharedMemory) {
        return array<u64,5>(u64(demand.shared_bytes), u64(limits.shared_bytes), 0u64, 0u64, 0u64);
    }
    if (rejection == Rejection::SubgroupOperations) {
        return array<u64,5>(u64(requested_subgroup), u64(actual_subgroup), 0u64, 0u64, 0u64);
    }
    if (rejection == Rejection::Accelerations) {
        return array<u64,5>(demand.accelerations, u64(stage_accelerations), u64(set_accelerations), 0u64, 0u64);
    }
    return array<u64,5>(0u64);
}

address advance(address data, u64 offset) on cpu {
    return unsafe_address(address_bits(data) + offset);
}

u8 message_byte(address data, u64 offset) on cpu {
    return unsafe_position<u8>(advance(data, offset));
}

u64 format_diagnostic_integer(address output, u64 value, bool hexadecimal) on cpu {
    array<u8,20> digits = array<u8,20>(u8(0));
    let radix = hexadecimal ? 16u64 : 10u64;
    u64 remaining = value;
    u32 first = 19;
    for (index in 0..20) {
        first = 19 - index;
        let digit = u32(remaining % radix);
        digits[first] = u8(digit < 10 ? digit + 48 : digit + 87);
        remaining /= radix;
        if (remaining == 0u64) { break; }
    }
    for (index in first..20) {
        unsafe_position<u8>(advance(output, u64(index - first))) = digits[index];
    }
    return u64(20 - first);
}

u64 format_rejection(Rejection rejection, read array<u64,5> values, address output) on cpu {
    let messages = REJECTION_MESSAGES;
    let text = address_of(messages[0]);
    u32 message = 0;
    u64 position = 0u64;
    while (message < u32(rejection)) {
        if (message_byte(text, position) == u8(0)) { message += 1; }
        position += 1u64;
    }

    u64 length = 0u64;
    u64 argument = 0u64;
    let numbers = address_of(values[0]);
    while (true) {
        let byte = message_byte(text, position);
        if (byte == u8(0)) { return length; }
        if (byte == u8(64) || byte == u8(35)) {
            let value = unsafe_position<u64>(advance(numbers, argument * 8u64));
            length += format_diagnostic_integer(advance(output, length), value, byte == u8(35));
            argument += 1u64;
        } else {
            unsafe_position<u8>(advance(output, length)) = byte;
            length += 1u64;
        }
        position += 1u64;
    }
}

extern "C" void write_rejection(Rejection rejection, DeviceDemand demand, Limits limits,
    u32 requested_subgroup, u32 actual_subgroup, u32 stage_accelerations, u32 set_accelerations,
    address context, cfn<void,address,address,u64> emit) on cpu requires nonzero(emit) {
    // The longest template expanded with full-width u64 decimal and u32 hex values.
    array<u8,262> buffer = array<u8,262>(u8(0));
    let output = address_of(buffer[0]);
    let values = rejection_values(rejection, demand, limits, requested_subgroup,
        actual_subgroup, stage_accelerations, set_accelerations);
    let length = format_rejection(rejection, values, output);
    emit(context, output, length);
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
