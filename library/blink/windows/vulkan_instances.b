module blink.windows.vulkan_instances;
import blink.windows.native_rows;

extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap,u32 flags,u64 bytes) on cpu from "KERNEL32.dll";

struct VkApplicationInfo {
    u32 kind;
    address next;
    address application;
    u32 application_version;
    address engine;
    u32 engine_version;
    u32 api_version;
};
struct VkInstanceCreateInfo {
    u32 kind;
    address next;
    u32 flags;
    address application;
    u32 layer_count;
    address layers;
    u32 extension_count;
    address extensions;
};
struct VkExtensionProperties { array<u8,256> name; u32 version; };
struct Maintenance { u32 extensions; InstanceStatus status; };

const i32 OUT_OF_HOST_MEMORY = i32(-1);
const u32 CORE_API_VERSION = (1 << 22) | (2 << 12);
const u32 SURFACE_CAPABILITIES = 1;
const u32 KHR_MAINTENANCE = 2;
const u32 EXT_MAINTENANCE = 4;

address entry<const N:u32>(cfn<address,address,address> resolve,address instance,read array<u8,N> name) on cpu
    requires nonzero(resolve)
{
    return resolve(instance,address_of(name[0]));
}

bool extension_name<const N:u32>(address row,read array<u8,N> name) on cpu {
    u32 index=0;
    while (index < N) {
        if (unsafe_position<u8>(unsafe_address(address_bits(row)+u64(index))) != name[index]) { return false; }
        index+=1;
    }
    return true;
}

Maintenance maintenance_extensions(cfn<address,address,address> resolve) on cpu requires nonzero(resolve) {
    let function=entry(resolve,address(),"vkEnumerateInstanceExtensionProperties\0");
    if (function == address()) {
        return Maintenance(0,InstanceStatus(InstanceStep::ExtensionsEntry,i32(0)));
    }
    let enumerate=unsafe_function<cfn<i32,address,address,address>>(function);
    u32 count=0;
    i32 status=enumerate(address(),address_of(count),address());
    if (status != 0) { return Maintenance(0,InstanceStatus(InstanceStep::ExtensionsCount,status)); }
    if (count == 0) { return Maintenance(0,InstanceStatus(InstanceStep::Ready,i32(0))); }
    let rows=HeapAlloc(GetProcessHeap(),0,u64(count)*size_of<VkExtensionProperties>());
    if (rows == address()) { return Maintenance(0,InstanceStatus(InstanceStep::Extensions,OUT_OF_HOST_MEMORY)); }
    status=enumerate(address(),address_of(count),rows);
    u32 features=0;
    if (status == 0) {
        u32 index=0;
        while (index < count) {
            let row=unsafe_address(address_bits(rows)+u64(index)*size_of<VkExtensionProperties>());
            if (extension_name(row,"VK_KHR_get_surface_capabilities2\0")) { features|=SURFACE_CAPABILITIES; }
            if (extension_name(row,"VK_KHR_surface_maintenance1\0")) { features|=KHR_MAINTENANCE; }
            if (extension_name(row,"VK_EXT_surface_maintenance1\0")) { features|=EXT_MAINTENANCE; }
            index+=1;
        }
    }
    free_bytes(rows);
    if (status != 0) { return Maintenance(0,InstanceStatus(InstanceStep::Extensions,status)); }
    return Maintenance((features & SURFACE_CAPABILITIES) == 0 ? 0 : features & (KHR_MAINTENANCE | EXT_MAINTENANCE),
        InstanceStatus(InstanceStep::Ready,i32(0)));
}

extern "C" InstanceStart create_instance(cfn<address,address,address> resolve,u32 presentation) on cpu
    requires nonzero(resolve)
{
    let create_entry=entry(resolve,address(),"vkCreateInstance\0");
    if (create_entry == address()) {
        return InstanceStart(address(),address(),0,InstanceStatus(InstanceStep::CreateEntry,i32(0)));
    }
    let create=unsafe_function<cfn<i32,address,address,address>>(create_entry);
    let application_name="BLCompute\0";
    VkApplicationInfo application=VkApplicationInfo(0,address(),address_of(application_name[0]),0,
        address_of(application_name[0]),0,CORE_API_VERSION);

    let surface="VK_KHR_surface\0";
    let win32_surface="VK_KHR_win32_surface\0";
    let capabilities="VK_KHR_get_surface_capabilities2\0";
    let khr_maintenance="VK_KHR_surface_maintenance1\0";
    let ext_maintenance="VK_EXT_surface_maintenance1\0";
    array<address,5> extensions;
    u32 count=0;
    u32 maintenance=0;
    if (presentation != 0) {
        let selected=maintenance_extensions(resolve);
        if (selected.status.step != InstanceStep::Ready) { return InstanceStart(address(),address(),0,selected.status); }
        maintenance=selected.extensions;
        extensions[0]=address_of(surface[0]);
        extensions[1]=address_of(win32_surface[0]);
        count=2;
        if (maintenance != 0) {
            extensions[count]=address_of(capabilities[0]);
            count+=1;
        }
        if ((maintenance & KHR_MAINTENANCE) != 0) {
            extensions[count]=address_of(khr_maintenance[0]);
            count+=1;
        }
        if ((maintenance & EXT_MAINTENANCE) != 0) {
            extensions[count]=address_of(ext_maintenance[0]);
            count+=1;
        }
    }
    let extension_pointer=count == 0 ? address() : address_of(extensions[0]);
    VkInstanceCreateInfo request=VkInstanceCreateInfo(1,address(),0,address_of(application),
        0,address(),count,extension_pointer);
    address instance=address();
    let status=create(address_of(request),address(),address_of(instance));
    if (status != 0) { return InstanceStart(address(),address(),0,InstanceStatus(InstanceStep::Create,status)); }
    let destroy=entry(resolve,instance,"vkDestroyInstance\0");
    if (destroy == address()) {
        return InstanceStart(address(),address(),0,InstanceStatus(InstanceStep::DestroyEntry,i32(0)));
    }
    return InstanceStart(instance,destroy,maintenance,InstanceStatus(InstanceStep::Ready,i32(0)));
}

extern "C" void destroy_instance(address instance,cfn<void,address,address> destroy) on cpu
    requires nonzero(destroy)
{
    destroy(instance,address());
}

extern "C" InstanceStatus physical_devices(cfn<address,address,address> resolve,address instance,
    address context,cfn<address,address,address> slot) on cpu
    requires nonzero(resolve) requires nonzero(slot)
{
    let enumerate_entry=entry(resolve,instance,"vkEnumeratePhysicalDevices\0");
    if (enumerate_entry == address()) { return InstanceStatus(InstanceStep::PhysicalEntry,i32(0)); }
    let properties_entry=entry(resolve,instance,"vkGetPhysicalDeviceProperties\0");
    if (properties_entry == address()) { return InstanceStatus(InstanceStep::PropertiesEntry,i32(0)); }
    let enumerate=unsafe_function<cfn<i32,address,address,address>>(enumerate_entry);
    let properties=unsafe_function<cfn<void,address,address>>(properties_entry);
    u32 count=0;
    i32 status=enumerate(instance,address_of(count),address());
    if (status != 0) { return InstanceStatus(InstanceStep::PhysicalCount,status); }
    if (count == 0) { return InstanceStatus(InstanceStep::Ready,i32(0)); }
    let rows=HeapAlloc(GetProcessHeap(),0,u64(count)*size_of<address>());
    if (rows == address()) { return InstanceStatus(InstanceStep::Physical,OUT_OF_HOST_MEMORY); }
    status=enumerate(instance,address_of(count),rows);
    if (status == 0) {
        u32 index=0;
        while (index < count) {
            let physical=unsafe_position<address>(unsafe_address(address_bits(rows)+u64(index)*size_of<address>()));
            properties(physical,slot(context,physical));
            index+=1;
        }
    }
    free_bytes(rows);
    return status == 0 ? InstanceStatus(InstanceStep::Ready,i32(0)) : InstanceStatus(InstanceStep::Physical,status);
}

extern "C" void visit_device_candidates(usize count,address context,
    cfn<u32,address,usize> discrete,cfn<u32,address,usize> visit) on cpu
    requires nonzero(discrete) requires nonzero(visit) {
    usize index=0u64;
    while (index < count) {
        if (discrete(context,index) != 0 && visit(context,index) != 0) { return; }
        index+=1u64;
    }
    index=0u64;
    while (index < count) {
        if (discrete(context,index) == 0 && visit(context,index) != 0) { return; }
        index+=1u64;
    }
}
