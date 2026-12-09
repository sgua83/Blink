module blink.windows.vulkan_instances;
import blink.windows.vulkan_device_admission;

enum InstanceStep:u32 {
    Ready=0; CreateEntry=1; ExtensionsEntry=2; ExtensionsCount=3; Extensions=4;
    Create=5; DestroyEntry=6; PhysicalEntry=7; PropertiesEntry=8; PhysicalCount=9; Physical=10;
};
struct InstanceStatus { InstanceStep step; i32 code; };
struct InstanceStart { address instance; address destroy; u32 maintenance; InstanceStatus status; };

struct InstanceLoader { handle library; address resolve; };

// Windows loading errors use os_code. A loaded driver returns the Vulkan instance status.
extern "C" u32 create_instance(u32 presentation,write InstanceLoader loader,write InstanceStart started,write i32 os_code) on cpu
    ensures initialized(loader, returned != 0)
    ensures initialized(started, returned != 0)
    ensures initialized(os_code, returned == 0);
// The last instance consumer releases the instance before unloading its driver.
extern "C" void destroy_instance(address instance,cfn<void,address,address> destroy,handle library) on cpu
    requires nonzero(destroy);

struct PhysicalDeviceInfo {
    Limits limits;
    array<u8,256> name;
    u32 device_type;
    f32 timestamp_period;
    u64 storage_alignment;
    u32 workgroup_count_x;
    u32 workgroup_count_y;
};

// The query owns the native driver record. The callback borrows only the properties used by consumers.
extern "C" InstanceStatus physical_devices(cfn<address,address,address> resolve,address instance,
    address context,cfn<void,address,address,address> visit) on cpu
    requires nonzero(resolve) requires nonzero(visit);

// The original physical-device list remains in driver order. Stop immediately
// when the consumer accepts a device or receives a terminal error.
extern "C" void visit_device_candidates(usize count,address context,
    cfn<u32,address,usize> discrete,cfn<u32,address,usize> visit) on cpu
    requires nonzero(discrete) requires nonzero(visit);
