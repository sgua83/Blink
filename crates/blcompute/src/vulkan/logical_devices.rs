use super::{DestroyDevice, Result, VkDevice, VkPhysicalDevice, VkQueue,
    admission::{PropertyAdmission, Rejection, RequiredFeatures}, check, ray};
use std::ffi::{c_char,c_void};

pub(super) type QueryFeatures = unsafe extern "system" fn(VkPhysicalDevice,*mut c_void);
pub(super) type QueryProperties = unsafe extern "system" fn(VkPhysicalDevice,*mut c_void);
pub(super) type EnumerateExtensions = unsafe extern "system" fn(VkPhysicalDevice,*const c_char,*mut u32,*mut c_void) -> i32;
pub(super) type CreateDevice = unsafe extern "system" fn(VkPhysicalDevice,*const c_void,*const c_void,*mut VkDevice) -> i32;
type QueueEntry = unsafe extern "system" fn(VkDevice,u32,u32,*mut VkQueue);
pub(super) const MEMORY_BUDGET: u32 = 128;

#[repr(C)]
pub(super) struct FeatureProbe {
    device_address: u32, shader_int64: u32, shader_float64: u32, acceleration: u32,
    ray_query: u32, position_fetch: u32, subgroup_size_control: u32, full_subgroups: u32,
    pub rejection: Rejection,
}
#[repr(u32)]
#[allow(dead_code)] // The native enumerator produces these result tags.
enum ExtensionStep { Ready, Count, List, Required }
#[repr(C)]
struct Extensions { enabled: u32, step: ExtensionStep, missing: u32, code: i32 }
#[repr(C)]
struct LogicalDevice { device: VkDevice, present_fences: u32, status: i32 }

pub(super) enum DeviceExtensions { Enabled(u32), Missing(&'static str) }

unsafe extern "C" {
    #[link_name = "blink.windows.vulkan_logical_devices::query_features"]
    pub(super) fn query_features(physical: VkPhysicalDevice, get: QueryFeatures, need: RequiredFeatures) -> FeatureProbe;
    #[link_name = "blink.windows.vulkan_logical_devices::query_properties"]
    pub(super) fn query_properties(physical: VkPhysicalDevice, get: QueryProperties, need: RequiredFeatures,
        features: FeatureProbe, accelerations: u64,
        ray: *mut ray::Properties) -> PropertyAdmission;
    #[link_name = "blink.windows.vulkan_logical_devices::max_buffer_size"]
    pub(super) fn max_buffer_size(physical: VkPhysicalDevice, get: QueryProperties) -> u64;
    #[link_name = "blink.windows.vulkan_logical_devices::enumerate_extensions"]
    fn enumerate_extensions(physical: VkPhysicalDevice, get: EnumerateExtensions, need: RequiredFeatures,
        presentation: u32, maintenance: u32) -> Extensions;
    #[link_name = "blink.windows.vulkan_logical_devices::create_device"]
    fn create_device(physical: VkPhysicalDevice, query: QueryFeatures, create: CreateDevice,
        need: RequiredFeatures, extensions: u32, family: u32) -> LogicalDevice;
    #[link_name = "blink.windows.vulkan_logical_devices::device_queue"]
    pub(super) fn device_queue(device: VkDevice, family: u32, get: QueueEntry) -> VkQueue;
    #[link_name = "blink.windows.vulkan_logical_devices::destroy_device"]
    pub(super) fn destroy_device(device: VkDevice, destroy: DestroyDevice);
}

pub(super) fn extensions(physical: VkPhysicalDevice, get: EnumerateExtensions, need: RequiredFeatures,
    presentation: bool, maintenance: u32) -> Result<DeviceExtensions>
{
    const REQUIRED: [&str; 7] = ["VK_KHR_shader_maximal_reconvergence", "VK_EXT_subgroup_size_control",
        "VK_KHR_swapchain", "VK_KHR_acceleration_structure", "VK_KHR_ray_query",
        "VK_KHR_deferred_host_operations", "VK_KHR_ray_tracing_position_fetch"];
    let result = unsafe { enumerate_extensions(physical,get,need,u32::from(presentation),maintenance) };
    match result.step {
        ExtensionStep::Ready => Ok(DeviceExtensions::Enabled(result.enabled)),
        ExtensionStep::Required => Ok(DeviceExtensions::Missing(REQUIRED[result.missing as usize])),
        ExtensionStep::Count => check(result.code,"vkEnumerateDeviceExtensionProperties(count)")
            .map(|()| DeviceExtensions::Enabled(result.enabled)),
        ExtensionStep::List => check(result.code,"vkEnumerateDeviceExtensionProperties")
            .map(|()| DeviceExtensions::Enabled(result.enabled)),
    }
}

pub(super) fn open(physical: VkPhysicalDevice, query: QueryFeatures, create: CreateDevice,
    need: RequiredFeatures, extensions: u32, family: u32) -> Result<(VkDevice,bool)>
{
    let result = unsafe { create_device(physical,query,create,need,extensions,family) };
    check(result.status,"vkCreateDevice")?;
    Ok((result.device,result.present_fences != 0))
}
