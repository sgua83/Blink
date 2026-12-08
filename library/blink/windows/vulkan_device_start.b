module blink.windows.vulkan_device_start;
import blink.windows.vulkan_logical_devices;

const u32 MEMORY_BUDGET = 128;

address resolve_entry<const N:u32>(address instance,read array<u8,N> name,cfn<address,address,address> resolve,
    address context,cfn<void,address,address,u64> label) on cpu requires nonzero(resolve) requires nonzero(label) {
    let symbol=address_of(name[0]);
    let result=resolve(instance,symbol);
    if (result == address()) { label(context,symbol,u64(N)-1u64); }
    return result;
}

extern "C" DeviceStart prepare_device(DeviceCandidate candidate,cfn<address,address,address> resolve,
    address ray,address context,cfn<void,address,address,u64> label) on cpu
    requires nonzero(resolve) requires nonzero(label) {
    DeviceStart result=DeviceStart(address(),address(),address(),address(),address(),0u64,0,0,0,0,
        PropertyAdmission(0,0,0,Rejection::Ready),Rejection::Ready,DeviceStep::Entry,i32(0));
    let instance=candidate.instance;
    let physical=candidate.physical;
    let need=candidate.need;
    let families=resolve_entry(instance,"vkGetPhysicalDeviceQueueFamilyProperties\0",resolve,context,label);
    if (families == address()) { return result; }
    result.query_memory=resolve_entry(instance,"vkGetPhysicalDeviceMemoryProperties\0",resolve,context,label);
    if (result.query_memory == address()) { return result; }
    let create=resolve_entry(instance,"vkCreateDevice\0",resolve,context,label);
    if (create == address()) { return result; }
    result.destroy=resolve_entry(instance,"vkDestroyDevice\0",resolve,context,label);
    if (result.destroy == address()) { return result; }
    result.get_device=resolve_entry(instance,"vkGetDeviceProcAddr\0",resolve,context,label);
    if (result.get_device == address()) { return result; }

    result.rejection=reject_limits(candidate.demand,candidate.limits);
    if (result.rejection != Rejection::Ready) {
        result.step=DeviceStep::Limits;
        return result;
    }
    let features_entry=resolve_entry(instance,"vkGetPhysicalDeviceFeatures2\0",resolve,context,label);
    if (features_entry == address()) { return result; }
    let features=unsafe_function<cfn<void,address,address>>(features_entry);
    let probe=query_features(physical,features,need);
    if (probe.rejection != Rejection::Ready) {
        result.rejection=probe.rejection;
        result.step=DeviceStep::Features;
        return result;
    }
    let properties_entry=resolve_entry(instance,"vkGetPhysicalDeviceProperties2\0",resolve,context,label);
    if (properties_entry == address()) { return result; }
    let properties=unsafe_function<cfn<void,address,address>>(properties_entry);
    result.properties=query_properties(physical,properties,need,probe,candidate.demand.accelerations,ray);
    if (result.properties.rejection != Rejection::Ready) {
        result.rejection=result.properties.rejection;
        result.step=DeviceStep::Properties;
        return result;
    }
    let queue=compute_queue(physical,unsafe_function<cfn<void,address,address,address>>(families));
    if (queue.allocation_failed != 0) { result.step=DeviceStep::QueueMemory; return result; }
    if (queue.found == 0) { result.step=DeviceStep::NoQueue; return result; }

    let extensions_entry=resolve_entry(instance,"vkEnumerateDeviceExtensionProperties\0",resolve,context,label);
    if (extensions_entry == address()) { return result; }
    let extensions=enumerate_extensions(physical,unsafe_function<cfn<i32,address,address,address,address>>(extensions_entry),
        need,candidate.presentation,candidate.maintenance);
    if (extensions.step == ExtensionStep::Required) {
        label_extension(extensions.missing,context,label);
        result.step=DeviceStep::RequiredExtension;
        return result;
    }
    if (extensions.step != ExtensionStep::Ready) {
        result.step=extensions.step == ExtensionStep::Count ? DeviceStep::ExtensionCount : DeviceStep::ExtensionList;
        result.status=extensions.code;
        return result;
    }
    if ((extensions.enabled & MEMORY_BUDGET) != 0) {
        result.query_budget=resolve_entry(instance,"vkGetPhysicalDeviceMemoryProperties2\0",resolve,context,label);
        if (result.query_budget == address()) { return result; }
    }
    if (candidate.limits.api_version >= ((1 << 22) | (3 << 12))) {
        result.max_buffer_size=max_buffer_size(physical,properties);
        result.limited=1;
    }
    let opened=create_device(physical,features,unsafe_function<cfn<i32,address,address,address,address>>(create),
        need,extensions.enabled,queue.index);
    if (opened.status != 0) {
        result.step=DeviceStep::Create;
        result.status=opened.status;
        return result;
    }
    result.device=opened.device;
    result.family=queue.index;
    result.timestamp_bits=queue.timestamp_bits;
    result.present_fences=opened.present_fences;
    result.step=DeviceStep::Ready;
    return result;
}
