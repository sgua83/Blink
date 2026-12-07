module blink.windows.vulkan_logical_devices;
import blink.windows.native_rows;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,u64 bytes) on cpu from "KERNEL32.dll";

struct VkFeatures2 { u32 kind; address next; array<u32,55> core; };
struct VkFeature1 { u32 kind; address next; u32 first; };
struct VkFeature2 { u32 kind; address next; u32 first; u32 second; };
struct VkFeature3 { u32 kind; address next; u32 first; u32 second; u32 third; };
struct VkFeature4 { u32 kind; address next; u32 first; u32 second; u32 third; u32 fourth; };
struct VkAccelerationFeatures {
    u32 kind; address next; u32 acceleration; u32 capture; u32 indirect; u32 host; u32 update_after_bind;
};
struct VkIndexingFeatures { u32 kind; address next; array<u32,20> capabilities; };
struct FeatureChain {
    VkFeatures2 features;
    VkFeature3 device_address;
    VkAccelerationFeatures acceleration;
    VkFeature1 ray_query;
    VkFeature1 position_fetch;
    VkFeature2 atomics;
    VkFeature3 storage8;
    VkFeature2 arithmetic8;
    VkFeature4 storage16;
    VkFeature2 subgroup_size;
    VkFeature1 subgroup_extended;
    VkFeature1 reconvergence;
    VkIndexingFeatures indexing;
};

const u32 FEATURES_2 = 1000059000;
const u32 PROPERTIES_2 = 1000059001;
const u32 MAINTENANCE_FEATURES = 1000275000;
const u32 SHADER_FLOAT_64 = 39;
const u32 SHADER_INT_64 = 40;
const u32 SHADER_INT_16 = 41;
const u32 SAMPLED_IMAGE_NON_UNIFORM = 4;

FeatureChain device_features(RequiredFeatures need,u32 enable) on cpu {
    array<u32,55> core=array<u32,55>(0);
    core[SHADER_FLOAT_64]=need.float64 & enable;
    core[SHADER_INT_64]=enable;
    core[SHADER_INT_16]=need.integer16 & enable;
    array<u32,20> indexed=array<u32,20>(0);
    indexed[SAMPLED_IMAGE_NON_UNIFORM]=enable;
    return FeatureChain(
        VkFeatures2(FEATURES_2,address(),core),
        VkFeature3(1000257000,address(),enable,0,0),
        VkAccelerationFeatures(1000150013,address(),enable,0,0,0,0),
        VkFeature1(1000348013,address(),enable),
        VkFeature1(1000481000,address(),enable),
        VkFeature2(1000180000,address(),need.atomic64 & enable,need.shared_atomic64 & enable),
        VkFeature3(1000177000,address(),enable,0,0),
        VkFeature2(1000082000,address(),0,enable),
        VkFeature4(1000083000,address(),enable,0,0,0),
        VkFeature2(1000225002,address(),enable,enable),
        VkFeature1(1000175000,address(),enable),
        VkFeature1(1000434000,address(),enable),
        VkIndexingFeatures(1000161001,address(),indexed));
}

void link_features(inout FeatureChain chain,RequiredFeatures need) on cpu {
    chain.features.next=address_of(chain.device_address);
    if (need.ray_query != 0) {
        chain.device_address.next=address_of(chain.acceleration);
        chain.acceleration.next=address_of(chain.ray_query);
        if (need.position_fetch != 0) { chain.ray_query.next=address_of(chain.position_fetch); }
    }
    if (need.atomic64 != 0 || need.shared_atomic64 != 0) {
        chain.atomics.next=chain.features.next;
        chain.features.next=address_of(chain.atomics);
    }
    if (need.integer8 != 0) {
        chain.storage8.next=chain.features.next;
        chain.arithmetic8.next=address_of(chain.storage8);
        chain.features.next=address_of(chain.arithmetic8);
    }
    if (need.integer16 != 0) {
        chain.storage16.next=chain.features.next;
        chain.features.next=address_of(chain.storage16);
    }
    if (need.sorting != 0) {
        chain.subgroup_size.next=chain.features.next;
        chain.features.next=address_of(chain.subgroup_size);
    }
    if (need.subgroup_extended != 0) {
        chain.subgroup_extended.next=chain.features.next;
        chain.features.next=address_of(chain.subgroup_extended);
    }
    if (need.reconvergence != 0) {
        chain.reconvergence.next=chain.features.next;
        chain.features.next=address_of(chain.reconvergence);
    }
    if (need.texture_indexing != 0) {
        chain.indexing.next=chain.features.next;
        chain.features.next=address_of(chain.indexing);
    }
}

extern "C" FeatureProbe query_features(address physical,cfn<void,address,address> get,RequiredFeatures need) on cpu
    requires nonzero(get)
{
    FeatureChain chain=device_features(need,0);
    link_features(chain,need);
    get(physical,address_of(chain.features));
    let actual=DriverFeatures(chain.atomics.first,chain.atomics.second,chain.arithmetic8.second,chain.storage8.first,
        chain.features.core[SHADER_INT_16],chain.storage16.first,chain.subgroup_extended.first,
        chain.indexing.capabilities[SAMPLED_IMAGE_NON_UNIFORM],chain.reconvergence.first);
    return FeatureProbe(chain.device_address.first,chain.features.core[SHADER_INT_64],
        chain.features.core[SHADER_FLOAT_64],chain.acceleration.acceleration,chain.ray_query.first,
        chain.position_fetch.first,chain.subgroup_size.first,chain.subgroup_size.second,reject_features(need,actual));
}

struct VkFloatControls {
    u32 kind; address next;
    u32 denorm_behavior; u32 rounding_behavior;
    u32 signed_zero16; u32 signed_zero32; u32 signed_zero64;
    u32 denorm16; u32 denorm32; u32 denorm64;
    u32 flush16; u32 flush32; u32 flush64;
    u32 nearest16; u32 nearest32; u32 nearest64;
    u32 zero16; u32 zero32; u32 zero64;
};
struct VkSubgroup { u32 kind; address next; u32 size; u32 stages; u32 operations; u32 quad; };
struct VkSubgroupSize { u32 kind; address next; u32 minimum; u32 maximum; u32 groups; u32 stages; };
struct VkAccelerationProperties {
    u32 kind; address next; u64 geometries; u64 instances; u64 primitives;
    u32 per_stage; u32 per_stage_update; u32 per_set; u32 per_set_update; u32 scratch_alignment;
};

// Vulkan x64 VkPhysicalDeviceProperties occupies 824 bytes with 8-byte alignment.
// These queries consume the extension records appended to the base properties.
struct VkProperties2 { u32 kind; address next; array<u64,103> properties; };
struct VkMaintenance4Properties { u32 kind; address next; u64 max_buffer_size; };
struct VkPhysicalDeviceIDProperties {
    u32 kind; address next; array<u8,16> device_uuid; array<u8,16> driver_uuid;
    array<u8,8> luid; u32 node_mask; u32 luid_valid;
};

void query_property_chain(address physical,cfn<void,address,address> get,address next) on cpu requires nonzero(get) {
    VkProperties2 properties=VkProperties2(PROPERTIES_2,next,array<u64,103>(0u64));
    get(physical,address_of(properties));
}

extern "C" void query_device_uuid(address physical,cfn<void,address,address> get,write array<u8,16> output) on cpu
    requires nonzero(get)
{
    VkPhysicalDeviceIDProperties identity=VkPhysicalDeviceIDProperties(1000071004,address(),
        array<u8,16>(u8(0)),array<u8,16>(u8(0)),array<u8,8>(u8(0)),0,0);
    query_property_chain(physical,get,address_of(identity));
    output=identity.device_uuid;
}

extern "C" u64 max_buffer_size(address physical,cfn<void,address,address> get) on cpu requires nonzero(get) {
    VkMaintenance4Properties buffer=VkMaintenance4Properties(1000413001,address(),0u64);
    query_property_chain(physical,get,address_of(buffer));
    return buffer.max_buffer_size;
}

extern "C" PropertyAdmission query_properties(address physical,cfn<void,address,address> get,RequiredFeatures need,
    FeatureProbe features,u64 accelerations,address ray) on cpu requires nonzero(get)
{
    VkAccelerationProperties ray_properties=VkAccelerationProperties(1000150014,address(),0u64,0u64,0u64,0,0,0,0,0);
    VkFloatControls floats=VkFloatControls(1000197000,need.ray_query != 0 ? address_of(ray_properties) : address(),
        0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0);
    VkSubgroupSize sizes=VkSubgroupSize(1000225000,floats.next,0,0,0,0);
    if (need.sorting != 0) { floats.next=address_of(sizes); }
    VkSubgroup subgroup=VkSubgroup(1000094000,address_of(floats),0,0,0,0);
    query_property_chain(physical,get,address_of(subgroup));
    unsafe_position<VkAccelerationProperties>(ray)=ray_properties;
    let actual=DriverProperties(floats.denorm32,floats.signed_zero32,floats.denorm64,floats.signed_zero64,
        subgroup.stages,subgroup.operations,features.subgroup_size_control,features.full_subgroups,
        sizes.minimum,sizes.maximum,sizes.groups,sizes.stages,features.device_address,features.shader_int64,
        features.acceleration,features.ray_query,features.position_fetch,features.shader_float64,
        ray_properties.per_stage,ray_properties.per_set);
    return device_properties(need,actual,accelerations);
}

const u32 RECONVERGENCE = 1;
const u32 SUBGROUP_SIZE = 2;
const u32 SWAPCHAIN = 4;
const u32 ACCELERATION_STRUCTURE = 8;
const u32 RAY_QUERY = 16;
const u32 DEFERRED_OPERATIONS = 32;
const u32 POSITION_FETCH = 64;
const u32 MEMORY_BUDGET = 128;
const u32 KHR_MAINTENANCE = 256;
const u32 EXT_MAINTENANCE = 512;
const u32 SWAPCHAIN_MAINTENANCE = KHR_MAINTENANCE | EXT_MAINTENANCE;
const i32 OUT_OF_HOST_MEMORY = i32(-1);

struct VkExtensionProperties { array<u8,256> name; u32 version; };
struct DeviceExtensionNames {
    array<u8,36> reconvergence;
    array<u8,29> subgroup_size;
    array<u8,17> swapchain;
    array<u8,30> acceleration;
    array<u8,17> ray_query;
    array<u8,32> deferred_operations;
    array<u8,34> position_fetch;
    array<u8,21> memory_budget;
    array<u8,30> khr_maintenance;
    array<u8,30> ext_maintenance;
};

DeviceExtensionNames extension_names() on cpu {
    return DeviceExtensionNames("VK_KHR_shader_maximal_reconvergence\0","VK_EXT_subgroup_size_control\0",
        "VK_KHR_swapchain\0","VK_KHR_acceleration_structure\0","VK_KHR_ray_query\0",
        "VK_KHR_deferred_host_operations\0","VK_KHR_ray_tracing_position_fetch\0","VK_EXT_memory_budget\0",
        "VK_KHR_swapchain_maintenance1\0","VK_EXT_swapchain_maintenance1\0");
}

array<address,10> extension_addresses(read DeviceExtensionNames names) on cpu {
    return array<address,10>(address_of(names.reconvergence[0]),address_of(names.subgroup_size[0]),
        address_of(names.swapchain[0]),address_of(names.acceleration[0]),address_of(names.ray_query[0]),
        address_of(names.deferred_operations[0]),address_of(names.position_fetch[0]),address_of(names.memory_budget[0]),
        address_of(names.khr_maintenance[0]),address_of(names.ext_maintenance[0]));
}

bool same_extension(address actual,address expected) on cpu {
    u64 index=0u64;
    while (true) {
        let a=unsafe_position<u8>(unsafe_address(address_bits(actual)+index));
        let b=unsafe_position<u8>(unsafe_address(address_bits(expected)+index));
        if (a != b) { return false; }
        if (b == u8(0)) { return true; }
        index+=1u64;
    }
}

u32 supported_extensions(address rows,u32 count,read array<address,10> names) on cpu {
    u32 available=0;
    u32 index=0;
    while (index < count) {
        let row=unsafe_address(address_bits(rows)+u64(index)*size_of<VkExtensionProperties>());
        for (i in 0..10) {
            if (same_extension(row,names[i])) { available|=1 << i; }
        }
        index+=1;
    }
    return available;
}

extern "C" DeviceExtensions enumerate_extensions(address physical,cfn<i32,address,address,address,address> get,
    RequiredFeatures need,u32 presentation,u32 maintenance) on cpu requires nonzero(get)
{
    u32 count=0;
    let capacity=get(physical,address(),address_of(count),address());
    if (capacity != 0) { return DeviceExtensions(0,ExtensionStep::Count,0,capacity); }
    u32 available=0;
    if (count != 0) {
        let list=HeapAlloc(GetProcessHeap(),0,u64(count)*size_of<VkExtensionProperties>());
        if (list == address()) { return DeviceExtensions(0,ExtensionStep::List,0,OUT_OF_HOST_MEMORY); }
        let status=get(physical,address(),address_of(count),list);
        if (status != 0) {
            free_bytes(list);
            return DeviceExtensions(0,ExtensionStep::List,0,status);
        }
        let names=extension_names();
        let addresses=extension_addresses(names);
        available=supported_extensions(list,count,addresses);
        free_bytes(list);
    }
    u32 required=0;
    if (need.reconvergence != 0) { required|=RECONVERGENCE; }
    if (need.sorting != 0) { required|=SUBGROUP_SIZE; }
    if (presentation != 0) { required|=SWAPCHAIN; }
    if (need.ray_query != 0) { required|=ACCELERATION_STRUCTURE | RAY_QUERY | DEFERRED_OPERATIONS; }
    if (need.position_fetch != 0) { required|=POSITION_FETCH; }
    let missing=required & ~available;
    if (missing != 0) {
        for (i in 0..7) {
            if ((missing & (1 << i)) != 0) { return DeviceExtensions(0,ExtensionStep::Required,i,i32(0)); }
        }
    }
    u32 enabled=required | (available & MEMORY_BUDGET);
    if ((maintenance & 2) != 0 && (available & KHR_MAINTENANCE) != 0) { enabled|=KHR_MAINTENANCE; }
    else if ((maintenance & 4) != 0 && (available & EXT_MAINTENANCE) != 0) { enabled|=EXT_MAINTENANCE; }
    return DeviceExtensions(enabled,ExtensionStep::Ready,0,i32(0));
}

struct VkDeviceQueueCreateInfo {
    u32 kind; address next; u32 flags; u32 family; u32 count; address priorities;
};
struct VkDeviceCreateInfo {
    u32 kind; address next; u32 flags; u32 queue_count; address queues;
    u32 layer_count; address layers; u32 extension_count; address extensions; address features;
};

extern "C" LogicalDevice create_device(address physical,cfn<void,address,address> query,
    cfn<i32,address,address,address,address> create,RequiredFeatures need,u32 extensions,u32 family) on cpu
    requires nonzero(query) requires nonzero(create)
{
    FeatureChain chain=device_features(need,1);
    link_features(chain,need);
    VkFeature1 maintenance=VkFeature1(MAINTENANCE_FEATURES,address(),0);
    u32 enabled=extensions;
    if ((enabled & SWAPCHAIN_MAINTENANCE) != 0) {
        VkFeatures2 query_features=VkFeatures2(FEATURES_2,address_of(maintenance),array<u32,55>(0));
        query(physical,address_of(query_features));
        if (maintenance.first != 0) {
            maintenance.next=chain.features.next;
            chain.features.next=address_of(maintenance);
        } else {
            enabled &= ~SWAPCHAIN_MAINTENANCE;
        }
    }
    let names=extension_names();
    let addresses=extension_addresses(names);
    array<address,10> actual=array<address,10>(address());
    u32 count=0;
    u32 next=0;
    for (output in 0..10) {
        bool copied=false;
        for (input in next..10) {
            next=input+1;
            if ((enabled & (1 << input)) != 0) {
                actual[output]=addresses[input];
                count+=1;
                copied=true;
                break;
            }
        }
        if (!copied) { break; }
    }
    f32 priority=1.0;
    VkDeviceQueueCreateInfo queue=VkDeviceQueueCreateInfo(2,address(),0,family,1,address_of(priority));
    VkDeviceCreateInfo request=VkDeviceCreateInfo(3,address_of(chain.features),0,1,address_of(queue),
        0,address(),count,count == 0 ? address() : address_of(actual[0]),address());
    address device=address();
    let status=create(physical,address_of(request),address(),address_of(device));
    return LogicalDevice(device,maintenance.first,status);
}

extern "C" address device_queue(address device,u32 family,cfn<void,address,u32,u32,address> get) on cpu requires nonzero(get) {
    address queue=address();
    get(device,family,0,address_of(queue));
    return queue;
}

extern "C" void destroy_device(address device,cfn<void,address,address> destroy) on cpu requires nonzero(destroy) {
    destroy(device,address());
}

extern "C" void label_extension(u32 index,address context,cfn<void,address,address,u64> label) on cpu requires nonzero(label) {
    let names=extension_names();
    let addresses=extension_addresses(names);
    let name=unsafe_position<address>(unsafe_address(address_bits(address_of(addresses[0]))+u64(index)*size_of<address>()));
    u64 count=0u64;
    while (unsafe_position<u8>(unsafe_address(address_bits(name)+count)) != u8(0)) {
        count+=1u64;
    }
    label(context,name,count);
}
