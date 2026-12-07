module blink.windows.vulkan_ray;

const u32 VK_STRUCTURE_TYPE_BUILD_GEOMETRY_INFO_KHR = 1000150000;
const u32 VK_STRUCTURE_TYPE_DEVICE_ADDRESS_INFO_KHR = 1000150002;
const u32 VK_STRUCTURE_TYPE_GEOMETRY_INSTANCES_DATA_KHR = 1000150004;
const u32 VK_STRUCTURE_TYPE_GEOMETRY_TRIANGLES_DATA_KHR = 1000150005;
const u32 VK_STRUCTURE_TYPE_GEOMETRY_KHR = 1000150006;
const u32 VK_STRUCTURE_TYPE_CREATE_INFO_KHR = 1000150017;
const u32 VK_STRUCTURE_TYPE_BUILD_SIZES_INFO_KHR = 1000150020;

const u32 VK_FORMAT_R32G32B32_SFLOAT = 106;
const u32 VK_INDEX_TYPE_UINT32 = 1;
const u32 VK_GEOMETRY_TYPE_TRIANGLES_KHR = 0;
const u32 VK_GEOMETRY_TYPE_INSTANCES_KHR = 2;
const u32 VK_GEOMETRY_OPAQUE_BIT_KHR = 1;
const u32 VK_BUILD_TYPE_DEVICE_KHR = 1;

struct VkTrianglesData {
    u32 kind;
    address next;
    u32 format;
    u64 vertices;
    u64 stride;
    u32 max_vertex;
    u32 index_type;
    u64 indices;
    u64 transform;
};

struct VkInstancesData {
    u32 kind;
    address next;
    u32 pointers;
    u64 data;
};

struct VkTrianglesGeometry {
    u32 kind;
    address next;
    u32 geometry_type;
    VkTrianglesData triangles;
    u32 flags;
};

struct VkInstancesGeometry {
    u32 kind;
    address next;
    u32 geometry_type;
    VkInstancesData instances;
    array<u64,4> padding;
    u32 flags;
};

struct VkBuildGeometryInfo {
    u32 kind;
    address next;
    u32 structure_type;
    u32 flags;
    u32 mode;
    u64 source;
    u64 target;
    u32 geometry_count;
    address geometries;
    address pointers;
    u64 scratch;
};

struct VkBuildSizesInfo {
    u32 kind;
    address next;
    u64 structure;
    u64 update_scratch;
    u64 build_scratch;
};

struct VkCreateInfo {
    u32 kind;
    address next;
    u32 flags;
    u64 buffer;
    u64 offset;
    u64 size;
    u32 structure_type;
    u64 device_address;
};

struct VkBuildRangeInfo {
    u32 primitive_count;
    u32 primitive_offset;
    u32 first_vertex;
    u32 transform_offset;
};

struct VkDeviceAddressInfo {
    u32 kind;
    address next;
    u64 structure;
};

struct VkBufferCopy {
    u64 src_offset;
    u64 dst_offset;
    u64 size;
};

address resolve_ray_entry<const N:u32>(address device, read array<u8,N> name,
    cfn<address,address,address> resolve, address context,
    cfn<void,address,address,u64> label) on cpu
    requires nonzero(resolve) requires nonzero(label) {
    let symbol = address_of(name[0]);
    let entry = resolve(device, symbol);
    if (entry == address()) { label(context, symbol, u64(N) - 1u64); }
    return entry;
}

VkTrianglesGeometry make_triangles_geometry(RayGeometry geometry) on cpu {
    return VkTrianglesGeometry(
        VK_STRUCTURE_TYPE_GEOMETRY_KHR,
        address(),
        VK_GEOMETRY_TYPE_TRIANGLES_KHR,
        VkTrianglesData(
            VK_STRUCTURE_TYPE_GEOMETRY_TRIANGLES_DATA_KHR,
            address(),
            VK_FORMAT_R32G32B32_SFLOAT,
            geometry.primary,
            geometry.stride,
            geometry.max_vertex,
            VK_INDEX_TYPE_UINT32,
            geometry.secondary,
            0u64
        ),
        VK_GEOMETRY_OPAQUE_BIT_KHR
    );
}

VkInstancesGeometry make_instances_geometry(RayGeometry geometry) on cpu {
    return VkInstancesGeometry(
        VK_STRUCTURE_TYPE_GEOMETRY_KHR,
        address(),
        VK_GEOMETRY_TYPE_INSTANCES_KHR,
        VkInstancesData(
            VK_STRUCTURE_TYPE_GEOMETRY_INSTANCES_DATA_KHR,
            address(),
            geometry.pointers,
            geometry.primary
        ),
        array<u64,4>(0u64, 0u64, 0u64, 0u64),
        0
    );
}

extern "C" RayFunctions load_ray_functions(address device, cfn<address,address,address> resolve,
    address context, cfn<void,address,address,u64> label) on cpu
    requires nonzero(resolve) requires nonzero(label) {
    RayFunctions result = RayFunctions(address(), address(), address(), address(), address());
    let create = resolve_ray_entry(device, "vkCreateAccelerationStructureKHR\0", resolve, context, label);
    if (create == address()) { return result; }
    let destroy = resolve_ray_entry(device, "vkDestroyAccelerationStructureKHR\0", resolve, context, label);
    if (destroy == address()) { return result; }
    let sizes = resolve_ray_entry(device, "vkGetAccelerationStructureBuildSizesKHR\0", resolve, context, label);
    if (sizes == address()) { return result; }
    let build = resolve_ray_entry(device, "vkCmdBuildAccelerationStructuresKHR\0", resolve, context, label);
    if (build == address()) { return result; }
    let address_of_as = resolve_ray_entry(device, "vkGetAccelerationStructureDeviceAddressKHR\0", resolve, context, label);
    if (address_of_as == address()) { return result; }
    result.create = create;
    result.destroy = destroy;
    result.sizes = sizes;
    result.build = build;
    result.address_of_as = address_of_as;
    return result;
}

extern "C" RayBuildSizes query_build_sizes(address device,
    cfn<void,address,u32,address,address,address> get_sizes,
    u32 structure_type, u32 flags, u32 mode, u64 source,
    RayGeometry geometry, u32 count) on cpu
    requires nonzero(get_sizes) {
    let triangles = make_triangles_geometry(geometry);
    let instances = make_instances_geometry(geometry);
    let geometry_ptr = geometry.kind == VK_GEOMETRY_TYPE_TRIANGLES_KHR
        ? address_of(triangles)
        : address_of(instances);
    let info = VkBuildGeometryInfo(
        VK_STRUCTURE_TYPE_BUILD_GEOMETRY_INFO_KHR,
        address(),
        structure_type,
        flags,
        mode,
        source,
        0u64,
        1,
        geometry_ptr,
        address(),
        0u64
    );
    let sizes = VkBuildSizesInfo(
        VK_STRUCTURE_TYPE_BUILD_SIZES_INFO_KHR,
        address(),
        0u64,
        0u64,
        0u64
    );
    let max_count = count;
    get_sizes(device, VK_BUILD_TYPE_DEVICE_KHR, address_of(info), address_of(max_count), address_of(sizes));
    return RayBuildSizes(sizes.structure, sizes.update_scratch, sizes.build_scratch);
}

extern "C" CreatedAcceleration create_acceleration_structure(address device,
    cfn<i32,address,address,address,address> create_fn,
    u64 buffer, u64 size, u32 structure_type) on cpu
    requires nonzero(create_fn) {
    let info = VkCreateInfo(
        VK_STRUCTURE_TYPE_CREATE_INFO_KHR,
        address(),
        0,
        buffer,
        0u64,
        size,
        structure_type,
        0u64
    );
    u64 handle = 0u64;
    let status = create_fn(device, address_of(info), address(), address_of(handle));
    return CreatedAcceleration(handle, status);
}

extern "C" void record_acceleration_build(address commands,
    cfn<void,address,u32,address,address> build_fn,
    u32 structure_type, u32 flags, u32 mode, u64 source, u64 target,
    u64 scratch_address, u64 scratch_alignment, RayGeometry geometry, u32 count) on cpu
    requires nonzero(build_fn) requires nonzero(scratch_alignment) {
    let triangles = make_triangles_geometry(geometry);
    let instances = make_instances_geometry(geometry);
    let geometry_ptr = geometry.kind == VK_GEOMETRY_TYPE_TRIANGLES_KHR
        ? address_of(triangles)
        : address_of(instances);
    let remainder = scratch_address % scratch_alignment;
    let aligned_scratch = remainder == 0u64
        ? scratch_address
        : scratch_address + (scratch_alignment - remainder);
    let info = VkBuildGeometryInfo(
        VK_STRUCTURE_TYPE_BUILD_GEOMETRY_INFO_KHR,
        address(),
        structure_type,
        flags,
        mode,
        source,
        target,
        1,
        geometry_ptr,
        address(),
        aligned_scratch
    );
    let range = VkBuildRangeInfo(count, 0, 0, 0);
    let range_ptr = address_of(range);
    build_fn(commands, 1, address_of(info), address_of(range_ptr));
}

extern "C" u64 acceleration_device_address(address device,
    cfn<u64,address,address> address_fn, u64 handle) on cpu
    requires nonzero(address_fn) {
    let info = VkDeviceAddressInfo(VK_STRUCTURE_TYPE_DEVICE_ADDRESS_INFO_KHR, address(), handle);
    return address_fn(device, address_of(info));
}

extern "C" void destroy_acceleration_structure(address device,
    cfn<void,address,u64,address> destroy_fn, u64 handle) on cpu
    requires nonzero(destroy_fn) {
    if (handle != 0u64) {
        destroy_fn(device, handle, address());
    }
}

extern "C" void write_instance_record(address destination, address transform,
    u64 blas_address) on cpu {
    let dst = address_bits(destination);
    let src = address_bits(transform);
    u64 index = 0u64;
    while (index < 12u64) {
        let byte_offset = index * 4u64;
        unsafe_position<f32>(unsafe_address(dst + byte_offset)) =
            unsafe_position<f32>(unsafe_address(src + byte_offset));
        index += 1u64;
    }
    unsafe_position<u32>(unsafe_address(dst + 48u64)) = 0xff000000;
    unsafe_position<u32>(unsafe_address(dst + 52u64)) = 0;
    unsafe_position<u32>(unsafe_address(dst + 56u64)) = u32(blas_address & 0xffffffffu64);
    unsafe_position<u32>(unsafe_address(dst + 60u64)) = u32(blas_address >> 32u64);
}

extern "C" u64 write_page_instance_pointers(address destination, u64 page_base,
    u64 page_bytes) on cpu {
    u64 offset = 0u64;
    u64 index = 0u64;
    while (offset < page_bytes) {
        let slot = unsafe_address(address_bits(destination) + index * 8u64);
        unsafe_position<u64>(slot) = page_base + offset;
        offset += 64u64;
        index += 1u64;
    }
    return index;
}

extern "C" void copy_buffer_region(address commands,
    cfn<void,address,u64,u64,u32,address> copy_fn,
    u64 src, u64 dst, u64 src_offset, u64 dst_offset, u64 size) on cpu
    requires nonzero(copy_fn) {
    let region = VkBufferCopy(src_offset, dst_offset, size);
    copy_fn(commands, src, dst, 1, address_of(region));
}
