//! Native buffer allocation and suballocation are owned by Blink.
use super::*;

pub(super) type CreateBuffer =
    unsafe extern "system" fn(VkDevice, *const c_void, *const c_void, *mut VkBuffer) -> i32;
pub(super) type Requirements = unsafe extern "system" fn(VkDevice, *const c_void, *mut c_void);
pub(super) type AddressFor = unsafe extern "system" fn(VkDevice, *const c_void) -> u64;
type Allocate = unsafe extern "system" fn(VkDevice, *const VkMemoryAllocateInfo, *const c_void, *mut VkDeviceMemory) -> i32;
type Map = unsafe extern "system" fn(VkDevice, VkDeviceMemory, u64, u64, u32, *mut *mut c_void) -> i32;
type Bind = unsafe extern "system" fn(VkDevice, VkBuffer, VkDeviceMemory, u64) -> i32;
type Destroy = unsafe extern "system" fn(VkDevice, u64, *const c_void);
type Unmap = unsafe extern "system" fn(VkDevice, VkDeviceMemory);

#[repr(C)]
#[derive(Default)]
pub(super) struct Pool {
    first: *mut c_void,
    last: *mut c_void,
}

#[repr(C)]
pub(super) struct Range {
    block: *mut c_void,
    pub offset: u64,
    pub bytes: u64,
}

#[repr(C)]
pub(super) struct MemoryInfo {
    pub memory: VkDeviceMemory,
    pub allocation_bytes: u64,
    pub mapped: *mut u8,
    pub memory_type: u32,
}

#[repr(C)]
struct Request {
    bytes: u64,
    alignment: u64,
    limit: u64,
    limited: u32,
    usage: u32,
    properties: u32,
}

#[repr(C)]
struct MemoryTypes {
    records: *const VkMemoryType,
    count: u32,
}

#[repr(u32)]
enum Failure {
    None,
    Limit,
    Buffer,
    MemoryType,
    Allocate,
    Map,
    Bind,
}

#[repr(C)]
struct Start {
    buffer: VkBuffer,
    size: u64,
    range: Range,
    failure: Failure,
    status: i32,
    memory_type: u32,
    allocation_bytes: u64,
}

#[repr(C)]
struct Release {
    destroy_buffer: Destroy,
    free_memory: Destroy,
    unmap: Unmap,
}

impl Release {
    fn from_device(inner: &Inner) -> Self {
        let driver = &inner.functions;
        Self { destroy_buffer: driver.vkDestroyBuffer, free_memory: driver.vkFreeMemory,
            unmap: driver.vkUnmapMemory }
    }
}

#[repr(C)]
struct Driver {
    create_buffer: CreateBuffer,
    requirements: Requirements,
    allocate: Allocate,
    map: Map,
    bind: Bind,
    release: Release,
}

unsafe extern "C" {
    #[link_name = "blink.windows.vulkan_buffers::create_buffer"]
    fn create_buffer(pool: *mut Pool, device: VkDevice, request: Request,
        types: MemoryTypes, driver: Driver) -> Start;
    #[link_name = "blink.windows.vulkan_buffers::buffer_memory_info"]
    fn buffer_memory_info(range: *const Range) -> MemoryInfo;
    #[link_name = "blink.windows.vulkan_buffers::buffer_device_address"]
    fn buffer_device_address(device: VkDevice, buffer: VkBuffer, query: AddressFor) -> u64;
    #[link_name = "blink.windows.vulkan_buffers::release_buffer"]
    fn release_buffer(pool: *mut Pool, device: VkDevice, buffer: VkBuffer, range: *const Range,
        driver: Release);
}

pub(super) fn create(inner: &Inner, bytes: u64, usage: u32, properties: u32, alignment: u64)
    -> Result<(VkBuffer, u64, Range)>
{
    let limit = inner.max_buffer_size.unwrap_or_default();
    let request = Request { bytes, alignment, limit,
        limited: u32::from(inner.max_buffer_size.is_some()), usage, properties };
    let types = MemoryTypes { records: inner.memory.memoryTypes.as_ptr(), count: inner.memory.memoryTypeCount };
    let f = &inner.functions;
    let driver = Driver { create_buffer: f.vkCreateBuffer, requirements: f.vkGetBufferMemoryRequirements2,
        allocate: f.vkAllocateMemory, map: f.vkMapMemory, bind: f.vkBindBufferMemory,
        release: Release::from_device(inner) };
    let value = unsafe { create_buffer(inner.buffer_memory.get(), inner.owner.device, request, types, driver) };
    match value.failure {
        Failure::None => (),
        Failure::Limit => return Err(error(format!(
            "VkBuffer 请求 {} 字节超过设备 maxBufferSize={limit}，usage={usage:#x}", value.size
        ))),
        Failure::Buffer => check(value.status, "vkCreateBuffer")?,
        Failure::MemoryType => return Err(error(format!("目标设备缺少内存类型 flags={properties:#x}"))),
        Failure::Allocate => {
            let ty = inner.memory.memoryTypes[value.memory_type as usize];
            return Err(error(format!(
                "vkAllocateMemory 返回 VkResult {}：block_bytes={} memory_type={} properties={:#x} heap={} heap_bytes={}",
                value.status, value.allocation_bytes, value.memory_type, ty.propertyFlags, ty.heapIndex,
                inner.memory.memoryHeaps[ty.heapIndex as usize].size
            )));
        }
        Failure::Map => check(value.status, "vkMapMemory(buffer block)")?,
        Failure::Bind => check(value.status, "vkBindBufferMemory")?,
    }
    Ok((value.buffer, value.size, value.range))
}

pub(super) fn address(inner: &Inner, buffer: VkBuffer) -> u64 {
    unsafe { buffer_device_address(inner.owner.device, buffer, inner.functions.vkGetBufferDeviceAddress) }
}

impl Range {
    pub(super) fn info(&self) -> MemoryInfo {
        unsafe { buffer_memory_info(self) }
    }

    pub(super) fn release(&self, inner: &Inner, buffer: VkBuffer) {
        // Allocation keeps Inner alive until this native release has returned.
        unsafe { release_buffer(inner.buffer_memory.get(), inner.owner.device, buffer, self,
            Release::from_device(inner)); }
    }
}
