module blink.windows.vulkan_descriptors;
import blink.windows.native_rows;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap, u32 flags, u64 size) on cpu from "KERNEL32.dll";
extern "C" void abort() on cpu from "ucrtbase.dll";

struct DescriptorBuffer { u64 buffer; u64 offset; u64 bytes; };
struct Replacement { u64 binding; DescriptorBuffer buffer; };
struct VkDescriptorSetAllocateInfo { u32 kind; address next; u64 pool; u32 count; address layouts; };
struct VkWriteDescriptorSet {
    u32 kind;
    address next;
    u64 set;
    u32 binding;
    u32 element;
    u32 count;
    u32 descriptor;
    address image;
    address buffer;
    address texel;
};
struct VkWriteDescriptorSetAccelerationStructure {
    u32 kind;
    address next;
    u32 count;
    address handles;
};
struct AccelerationBinding { VkWriteDescriptorSetAccelerationStructure extension; u64 structure; };
struct Writer {
    address device;
    u64 pool;
    u64 layout;
    DescriptorSlots slots;
    address buffers;
    u64 buffer_count;
    u64 base_count;
    DescriptorStep step;
    u64 cursor;
    Rows sets;
};

address offset(address base, u64 bytes) on cpu { return unsafe_address(address_bits(base) + bytes); }
address write_at(address writes, u64 binding) on cpu {
    return offset(writes, binding * size_of<VkWriteDescriptorSet>());
}
address buffer_at(address buffers, u64 binding) on cpu {
    return offset(buffers, binding * size_of<DescriptorBuffer>());
}
VkWriteDescriptorSet buffer_write(u64 set, u64 binding, address buffer) on cpu {
    return VkWriteDescriptorSet(35, address(), set, u32(binding), 0, 1, 7, address(), buffer, address());
}

extern "C" address create_descriptor_writer(address device, u64 pool, u64 layout,
    DescriptorInputs inputs, DescriptorSlots slots) on cpu
    requires nonzero(inputs.textures.binding) requires nonzero(inputs.acceleration) requires nonzero(inputs.image)
{
    let base = inputs.buffer_count + inputs.acceleration_count + inputs.textures.count;
    let write_bytes = (base + 4u64) * size_of<VkWriteDescriptorSet>();
    let acceleration_bytes = inputs.acceleration_count * size_of<AccelerationBinding>();
    let bytes = size_of<Writer>() + write_bytes + acceleration_bytes + inputs.image_count * size_of<DescriptorImage>();
    let owner = HeapAlloc(GetProcessHeap(), 0, bytes);
    if (owner == address()) { return owner; }

    unsafe_position<Writer>(owner) = Writer(device, pool, layout, slots, inputs.buffers,
        inputs.buffer_count, base, DescriptorStep::Single, 0u64, empty_rows());
    let writes = offset(owner, size_of<Writer>());
    let acceleration_records = offset(writes, write_bytes);
    let image_records = offset(acceleration_records, acceleration_bytes);
    u64 i = 0u64;
    while (i < inputs.buffer_count) {
        unsafe_position<VkWriteDescriptorSet>(write_at(writes, i)) =
            buffer_write(0u64, i, buffer_at(inputs.buffers, i));
        i += 1u64;
    }
    i = 0u64;
    while (i < inputs.acceleration_count) {
        let record = offset(acceleration_records, i * size_of<AccelerationBinding>());
        let value = inputs.acceleration(inputs.accelerations, i);
        let binding = inputs.buffer_count + i;
        let handle_ref = address_of(unsafe_position<AccelerationBinding>(record).structure);
        unsafe_position<AccelerationBinding>(record) = AccelerationBinding(
            VkWriteDescriptorSetAccelerationStructure(1000150007, address(), 1, handle_ref), value);
        unsafe_position<VkWriteDescriptorSet>(write_at(writes, binding)) =
            VkWriteDescriptorSet(35, record, 0u64, u32(binding), 0, 1, 1000150000, address(), address(), address());
        i += 1u64;
    }
    i = 0u64;
    while (i < inputs.image_count) {
        unsafe_position<DescriptorImage>(offset(image_records, i * size_of<DescriptorImage>())) = inputs.image(inputs.images, i);
        i += 1u64;
    }
    u64 image = 0u64;
    i = 0u64;
    while (i < inputs.textures.count) {
        let descriptor = inputs.textures.binding(inputs.textures.entries, i);
        let binding = inputs.buffer_count + inputs.acceleration_count + i;
        unsafe_position<VkWriteDescriptorSet>(write_at(writes, binding)) =
            VkWriteDescriptorSet(35, address(), 0u64, u32(binding), 0, descriptor.count, descriptor.descriptor,
                offset(image_records, image * size_of<DescriptorImage>()), address(), address());
        image += u64(descriptor.count);
        i += 1u64;
    }
    return owner;
}

extern "C" void descriptor_step(address owner, DescriptorStep step) on cpu {
    unsafe_position<Writer>(owner).step = step;
    unsafe_position<Writer>(owner).cursor = 0u64;
}

void append_scratch(address writes, inout u64 count, u64 set, u64 binding, address buffer) on cpu {
    if (buffer != address()) {
        unsafe_position<VkWriteDescriptorSet>(write_at(writes, count)) = buffer_write(set, binding, buffer);
        count += 1u64;
    }
}

// Replacements are consumed in input order, including when two name the same root binding.
extern "C" i32 write_descriptor_set(address owner, address replacements, u64 replacement_count,
    DescriptorScratch scratch, DescriptorDriver driver, address output) on cpu
    requires nonzero(driver.allocate) requires nonzero(driver.update) {
    let writer = unsafe_position<Writer>(owner);
    if (writer.step == DescriptorStep::Reuse) {
        if (writer.cursor >= writer.sets.count) { abort(); return i32(0); }
        unsafe_position<u64>(output) = unsafe_position<u64>(
            offset(writer.sets.data, writer.cursor * size_of<u64>()));
        unsafe_position<Writer>(owner).cursor += 1u64;
        return i32(0);
    }

    if (writer.step == DescriptorStep::Capture &&
        !reserve_one(unsafe_position<Writer>(owner).sets, size_of<u64>())) {
        abort();
        return i32(0);
    }
    let request = VkDescriptorSetAllocateInfo(34, address(), writer.pool, 1, address_of(writer.layout));
    i32 status = driver.allocate(writer.device, address_of(request), output);
    if (status != 0) { return status; }

    let set = unsafe_position<u64>(output);
    let writes = offset(owner, size_of<Writer>());
    u64 i = 0u64;
    while (i < writer.base_count) {
        unsafe_position<VkWriteDescriptorSet>(write_at(writes, i)).set = set;
        i += 1u64;
    }
    i = 0u64;
    while (i < replacement_count) {
        let replacement = offset(replacements, i * size_of<Replacement>());
        let binding = unsafe_position<Replacement>(replacement).binding;
        if (binding < writer.buffer_count) {
            unsafe_position<VkWriteDescriptorSet>(write_at(writes, binding)).buffer =
                address_of(unsafe_position<Replacement>(replacement).buffer);
        }
        i += 1u64;
    }
    u64 count = writer.base_count;
    let resources = writer.base_count - writer.buffer_count;
    append_scratch(writes, count, set, writer.base_count, scratch.auxiliary);
    append_scratch(writes, count, set, writer.slots.indirect + resources, scratch.indirect);
    append_scratch(writes, count, set, writer.slots.selection + resources, scratch.selection);
    append_scratch(writes, count, set, writer.slots.scan_source + resources, scratch.scan_source);
    driver.update(writer.device, u32(count), writes, 0, address());

    i = 0u64;
    while (i < replacement_count) {
        let binding = unsafe_position<Replacement>(offset(replacements, i * size_of<Replacement>())).binding;
        if (binding < writer.buffer_count) {
            unsafe_position<VkWriteDescriptorSet>(write_at(writes, binding)).buffer =
                buffer_at(writer.buffers, binding);
        }
        i += 1u64;
    }
    if (writer.step == DescriptorStep::Capture) {
        let rows = unsafe_position<Writer>(owner).sets;
        unsafe_position<u64>(offset(rows.data, rows.count * size_of<u64>())) = set;
        unsafe_position<Writer>(owner).sets.count += 1u64;
    }
    return i32(0);
}

extern "C" void release_descriptor_writer(address owner) on cpu {
    free_bytes(unsafe_position<Writer>(owner).sets.data);
    free_bytes(owner);
}

