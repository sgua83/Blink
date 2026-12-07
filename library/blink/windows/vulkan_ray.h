module blink.windows.vulkan_ray;

struct RayFunctions {
    address create;
    address destroy;
    address sizes;
    address build;
    address address_of_as;
};

struct RayGeometry {
    u32 kind;
    u64 primary;
    u64 secondary;
    u64 stride;
    u32 max_vertex;
    u32 pointers;
};

struct RayBuildSizes {
    u64 structure;
    u64 update_scratch;
    u64 build_scratch;
};

struct CreatedAcceleration {
    u64 handle;
    i32 status;
};

extern "C" RayFunctions load_ray_functions(address device, cfn<address,address,address> resolve,
    address context, cfn<void,address,address,u64> label) on cpu
    requires nonzero(resolve) requires nonzero(label);

extern "C" RayBuildSizes query_build_sizes(address device,
    cfn<void,address,u32,address,address,address> get_sizes,
    u32 structure_type, u32 flags, u32 mode, u64 source,
    RayGeometry geometry, u32 count) on cpu
    requires nonzero(get_sizes);

extern "C" CreatedAcceleration create_acceleration_structure(address device,
    cfn<i32,address,address,address,address> create_fn,
    u64 buffer, u64 size, u32 structure_type) on cpu
    requires nonzero(create_fn);

extern "C" void record_acceleration_build(address commands,
    cfn<void,address,u32,address,address> build_fn,
    u32 structure_type, u32 flags, u32 mode, u64 source, u64 target,
    u64 scratch_address, u64 scratch_alignment, RayGeometry geometry, u32 count) on cpu
    requires nonzero(build_fn) requires nonzero(scratch_alignment);

extern "C" u64 acceleration_device_address(address device,
    cfn<u64,address,address> address_fn, u64 handle) on cpu
    requires nonzero(address_fn);

extern "C" void destroy_acceleration_structure(address device,
    cfn<void,address,u64,address> destroy_fn, u64 handle) on cpu
    requires nonzero(destroy_fn);

extern "C" void write_instance_record(address destination, address transform,
    u64 blas_address) on cpu;

extern "C" u64 write_page_instance_pointers(address destination, u64 page_base,
    u64 page_bytes) on cpu;

extern "C" void copy_buffer_region(address commands,
    cfn<void,address,u64,u64,u32,address> copy_fn,
    u64 src, u64 dst, u64 src_offset, u64 dst_offset, u64 size) on cpu
    requires nonzero(copy_fn);
