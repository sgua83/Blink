use super::{DestroyInstance, Gipa, InstanceOwner, Library, PhysicalDevice, Result, VkInstance, VkPhysicalDevice,
    VkPhysicalDeviceProperties, check, error, present::MaintenanceExtensions, zero};
use std::{ffi::c_void, ptr, rc::Rc};

#[repr(u32)]
#[allow(dead_code)] // The matching Blink instance module produces these values.
enum Step {
    Ready, CreateEntry, ExtensionsEntry, ExtensionsCount, Extensions, Create,
    DestroyEntry, PhysicalEntry, PropertiesEntry, PhysicalCount, Physical,
}

#[repr(C)]
struct Status { step: Step, code: i32 }

impl Status {
    fn result(self) -> Result<()> {
        let missing = match self.step {
            Step::Ready => return Ok(()),
            Step::CreateEntry => "vkCreateInstance",
            Step::ExtensionsEntry => "vkEnumerateInstanceExtensionProperties",
            Step::DestroyEntry => "vkDestroyInstance",
            Step::PhysicalEntry => "vkEnumeratePhysicalDevices",
            Step::PropertiesEntry => "vkGetPhysicalDeviceProperties",
            Step::ExtensionsCount => return check(self.code, "vkEnumerateInstanceExtensionProperties(count)"),
            Step::Extensions => return check(self.code, "vkEnumerateInstanceExtensionProperties"),
            Step::Create => return check(self.code, "vkCreateInstance"),
            Step::PhysicalCount => return check(self.code, "vkEnumeratePhysicalDevices(count)"),
            Step::Physical => return check(self.code, "vkEnumeratePhysicalDevices"),
        };
        Err(error(format!("Vulkan 缺少入口 {missing}")))
    }
}

#[repr(C)]
struct Start {
    instance: VkInstance,
    destroy: *const c_void,
    maintenance: u32,
    status: Status,
}

unsafe extern "C" {
    #[link_name = "blink.windows.vulkan_instances::create_instance"]
    fn create_instance(resolve: Gipa, presentation: u32) -> Start;
    #[link_name = "blink.windows.vulkan_instances::destroy_instance"]
    pub(super) fn destroy_instance(instance: VkInstance, destroy: DestroyInstance);
    #[link_name = "blink.windows.vulkan_instances::physical_devices"]
    fn physical_devices(resolve: Gipa, instance: VkInstance, context: *mut c_void,
        slot: unsafe extern "C" fn(*mut c_void, VkPhysicalDevice) -> *mut VkPhysicalDeviceProperties) -> Status;
}

pub(super) fn create(library: &Library, presentation: bool) -> Result<(VkInstance, DestroyInstance, MaintenanceExtensions)> {
    let started = unsafe { create_instance(library.gipa, u32::from(presentation)) };
    started.status.result()?;
    // The native creator returns the actual destroy entry with a successful instance.
    let destroy = unsafe { std::mem::transmute::<*const c_void, DestroyInstance>(started.destroy) };
    Ok((started.instance, destroy, MaintenanceExtensions::from_instance_bits(started.maintenance)))
}

pub(super) fn devices(owner: &Rc<InstanceOwner>) -> Result<Vec<PhysicalDevice>> {
    struct Collection<'a> { owner: &'a Rc<InstanceOwner>, devices: Vec<PhysicalDevice> }
    unsafe extern "C" fn slot(context: *mut c_void, physical: VkPhysicalDevice) -> *mut VkPhysicalDeviceProperties {
        let collection = unsafe { &mut *context.cast::<Collection<'_>>() };
        let index = collection.devices.len();
        collection.devices.push(PhysicalDevice { owner: collection.owner.clone(), physical, properties: zero() });
        ptr::from_mut(&mut collection.devices[index].properties)
    }
    let mut collection = Collection { owner, devices: Vec::new() };
    let status = unsafe {
        physical_devices(owner.library.gipa, owner.instance, ptr::from_mut(&mut collection).cast(), slot)
    };
    status.result()?;
    Ok(collection.devices)
}
