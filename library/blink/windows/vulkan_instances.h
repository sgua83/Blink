module blink.windows.vulkan_instances;

enum InstanceStep:u32 {
    Ready=0; CreateEntry=1; ExtensionsEntry=2; ExtensionsCount=3; Extensions=4;
    Create=5; DestroyEntry=6; PhysicalEntry=7; PropertiesEntry=8; PhysicalCount=9; Physical=10;
};
struct InstanceStatus { InstanceStep step; i32 code; };
struct InstanceStart { address instance; address destroy; u32 maintenance; InstanceStatus status; };

// The loader is borrowed until the last instance consumer releases its dispatch table.
extern "C" InstanceStart create_instance(cfn<address,address,address> resolve,u32 presentation) on cpu
    requires nonzero(resolve);
extern "C" void destroy_instance(address instance,cfn<void,address,address> destroy) on cpu
    requires nonzero(destroy);

// Each slot lends the final typed property record for the synchronous driver write.
extern "C" InstanceStatus physical_devices(cfn<address,address,address> resolve,address instance,
    address context,cfn<address,address,address> slot) on cpu
    requires nonzero(resolve) requires nonzero(slot);

// The original physical-device list remains in driver order. Stop immediately
// when the consumer accepts a device or receives a terminal error.
extern "C" void visit_device_candidates(usize count,address context,
    cfn<u32,address,usize> discrete,cfn<u32,address,usize> visit) on cpu
    requires nonzero(discrete) requires nonzero(visit);
