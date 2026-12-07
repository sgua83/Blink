module blink.windows.vulkan_logical_devices;
import blink.windows.vulkan_device_admission;

struct FeatureProbe {
    u32 device_address; u32 shader_int64; u32 shader_float64; u32 acceleration;
    u32 ray_query; u32 position_fetch; u32 subgroup_size_control; u32 full_subgroups;
    Rejection rejection;
};
enum ExtensionStep:u32 { Ready=0; Count=1; List=2; Required=3; };
struct DeviceExtensions { u32 enabled; ExtensionStep step; u32 missing; i32 code; };
struct LogicalDevice { address device; u32 present_fences; i32 status; };

extern "C" FeatureProbe query_features(address physical,cfn<void,address,address> get,RequiredFeatures need) on cpu
    requires nonzero(get);
extern "C" PropertyAdmission query_properties(address physical,cfn<void,address,address> get,RequiredFeatures need,
    FeatureProbe features,u64 accelerations,address ray) on cpu requires nonzero(get);
extern "C" u64 max_buffer_size(address physical,cfn<void,address,address> get) on cpu requires nonzero(get);
extern "C" DeviceExtensions enumerate_extensions(address physical,cfn<i32,address,address,address,address> get,
    RequiredFeatures need,u32 presentation,u32 maintenance) on cpu requires nonzero(get);
extern "C" LogicalDevice create_device(address physical,cfn<void,address,address> query,
    cfn<i32,address,address,address,address> create,RequiredFeatures need,u32 extensions,u32 family) on cpu
    requires nonzero(query) requires nonzero(create);
extern "C" void label_extension(u32 index,address context,cfn<void,address,address,u64> label) on cpu requires nonzero(label);
extern "C" void query_device_uuid(address physical,cfn<void,address,address> get,write array<u8,16> output) on cpu
    requires nonzero(get);
extern "C" address device_queue(address device,u32 family,cfn<void,address,u32,u32,address> get) on cpu requires nonzero(get);
extern "C" void destroy_device(address device,cfn<void,address,address> destroy) on cpu requires nonzero(destroy);
