module blink.windows.vulkan_device_start;
import blink.windows.vulkan_device_admission;

struct DeviceCandidate {
    address instance;
    address physical;
    Limits limits;
    RequiredFeatures need;
    DeviceDemand demand;
    u32 presentation;
    u32 maintenance;
};
enum DeviceStep : u32 {
    Ready=0; Entry=1; Limits=2; Features=3; Properties=4; QueueMemory=5; NoQueue=6;
    RequiredExtension=7; ExtensionCount=8; ExtensionList=9; Create=10;
};
struct DeviceStart {
    address device;
    address destroy;
    address get_device;
    address query_memory;
    address query_budget;
    u64 max_buffer_size;
    u32 limited;
    u32 family;
    u32 timestamp_bits;
    u32 present_fences;
    PropertyAdmission properties;
    Rejection rejection;
    DeviceStep step;
    i32 status;
};

// The borrowed properties and loader remain valid through the synchronous call.
// An accepted device transfers its handle and native destroy entry together.
extern "C" DeviceStart prepare_device(DeviceCandidate candidate,cfn<address,address,address> resolve,
    address ray,address context,cfn<void,address,address,u64> label) on cpu
    requires nonzero(resolve) requires nonzero(label);
