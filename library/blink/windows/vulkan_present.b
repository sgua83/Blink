module blink.windows.vulkan_present;

extern "C" address GetWindowDpiAwarenessContext(address window) on cpu from "USER32.dll";
extern "C" address SetThreadDpiAwarenessContext(address context) on cpu from "USER32.dll";
extern "C" u32 GetLastError() on cpu from "KERNEL32.dll";
extern "C" handle GetProcessHeap() on cpu from "KERNEL32.dll";
extern "C" address HeapAlloc(handle heap, u32 flags, u64 bytes) on cpu from "KERNEL32.dll";
extern "C" i32 HeapFree(handle heap, u32 flags, address memory) on cpu from "KERNEL32.dll";

const u32 VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO = 9;
const u32 VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER = 45;
const u32 VK_STRUCTURE_TYPE_SWAPCHAIN_CREATE_INFO_KHR = 1000001000;
const u32 VK_STRUCTURE_TYPE_PRESENT_INFO_KHR = 1000001001;
const u32 VK_STRUCTURE_TYPE_WIN32_SURFACE_CREATE_INFO_KHR = 1000009000;
const u32 VK_STRUCTURE_TYPE_SWAPCHAIN_PRESENT_FENCE_INFO_EXT = 1000275001;

const u32 VK_FORMAT_B8G8R8A8_UNORM = 44;
const u32 VK_COLOR_SPACE_SRGB_NONLINEAR_KHR = 0;
const u32 VK_IMAGE_USAGE_TRANSFER_DST_BIT = 2;
const u32 VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR = 1;
const u32 VK_PRESENT_MODE_FIFO_KHR = 2;
const u32 VK_IMAGE_LAYOUT_UNDEFINED = 0;
const u32 VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL = 7;
const u32 VK_IMAGE_LAYOUT_PRESENT_SRC_KHR = 1000001002;
const u32 VK_QUEUE_FAMILY_IGNORED = 0xffffffff;
const u32 HEAP_ZERO_MEMORY = 8;

struct VkExtent2D {
    u32 width;
    u32 height;
};

struct VkSurfaceCapabilities {
    u32 min_count;
    u32 max_count;
    VkExtent2D current;
    VkExtent2D min_extent;
    VkExtent2D max_extent;
    u32 max_layers;
    u32 transforms;
    u32 current_transform;
    u32 composite;
    u32 usage;
};

struct VkSurfaceFormat {
    u32 format;
    u32 color_space;
};

struct VkWin32SurfaceCreateInfo {
    u32 kind;
    address next;
    u32 flags;
    address hinstance;
    address hwnd;
};

struct VkSwapchainCreateInfo {
    u32 kind;
    address next;
    u32 flags;
    u64 surface;
    u32 min_count;
    u32 format;
    u32 color_space;
    VkExtent2D extent;
    u32 layers;
    u32 usage;
    u32 sharing;
    u32 family_count;
    address families;
    u32 transform;
    u32 composite;
    u32 present_mode;
    u32 clipped;
    u64 old_chain;
};

struct VkSemaphoreCreateInfo {
    u32 kind;
    address next;
    u32 flags;
};

struct VkPresentInfo {
    u32 kind;
    address next;
    u32 wait_count;
    address wait_semaphores;
    u32 chain_count;
    address chains;
    address indices;
    address results;
};

struct VkPresentFenceInfo {
    u32 kind;
    address next;
    u32 chain_count;
    address fences;
};

struct VkImageSubresourceRange {
    u32 aspect;
    u32 base_mip;
    u32 levels;
    u32 base_layer;
    u32 layers;
};

struct VkImageMemoryBarrier {
    u32 kind;
    address next;
    u32 src_access;
    u32 dst_access;
    u32 old_layout;
    u32 new_layout;
    u32 src_family;
    u32 dst_family;
    u64 image;
    VkImageSubresourceRange range;
};

address resolve_surface_entry<const N:u32>(address instance, read array<u8,N> name,
    cfn<address,address,address> resolve, address context,
    cfn<void,address,address,u64> label) on cpu
    requires nonzero(resolve) requires nonzero(label) {
    let symbol = address_of(name[0]);
    let entry = resolve(instance, symbol);
    if (entry == address()) { label(context, symbol, u64(N) - 1u64); }
    return entry;
}

void release_heap_block(address memory) on cpu {
    if (memory != address()) {
        HeapFree(GetProcessHeap(), 0, memory);
    }
}

void rollback_swapchain(
    address vk_instance, address device,
    u64 surface, u64 chain, u64 acquired,
    address images, address rendered, u32 rendered_count,
    cfn<void,address,u64,address> destroy_semaphore,
    cfn<void,address,u64,address> destroy_swapchain,
    address destroy_surface_raw) on cpu
    requires nonzero(destroy_semaphore)
    requires nonzero(destroy_swapchain) {
    if (rendered != address()) {
        u32 index = 0;
        while (index < rendered_count) {
            let slot = unsafe_address(address_bits(rendered) + u64(index) * 8u64);
            let semaphore = unsafe_position<u64>(slot);
            if (semaphore != 0u64) {
                destroy_semaphore(device, semaphore, address());
            }
            index += 1;
        }
        release_heap_block(rendered);
    }
    release_heap_block(images);
    if (acquired != 0u64) {
        destroy_semaphore(device, acquired, address());
    }
    if (chain != 0u64) {
        destroy_swapchain(device, chain, address());
    }
    if (surface != 0u64 && destroy_surface_raw != address()) {
        let destroy_surface = unsafe_function<cfn<void,address,u64,address>>(destroy_surface_raw);
        destroy_surface(vk_instance, surface, address());
    }
}

extern "C" DpiContextResult window_dpi_context(address window) on cpu {
    let context = GetWindowDpiAwarenessContext(window);
    if (context == address()) {
        return DpiContextResult(address(), GetLastError());
    }
    return DpiContextResult(context, 0);
}

extern "C" DpiContextResult enter_dpi_context(address context) on cpu {
    let previous = SetThreadDpiAwarenessContext(context);
    if (previous == address()) {
        return DpiContextResult(address(), GetLastError());
    }
    return DpiContextResult(previous, 0);
}

extern "C" void restore_dpi_context(address previous) on cpu {
    if (previous != address()) {
        SetThreadDpiAwarenessContext(previous);
    }
}

extern "C" SurfaceFunctions load_surface_functions(address instance,
    cfn<address,address,address> resolve, address context,
    cfn<void,address,address,u64> label) on cpu
    requires nonzero(resolve) requires nonzero(label) {
    SurfaceFunctions result = SurfaceFunctions(address(), address(), address(), address(), address());
    let create_surface = resolve_surface_entry(instance, "vkCreateWin32SurfaceKHR\0", resolve, context, label);
    if (create_surface == address()) { return result; }
    let destroy_surface = resolve_surface_entry(instance, "vkDestroySurfaceKHR\0", resolve, context, label);
    if (destroy_surface == address()) { return result; }
    let surface_support = resolve_surface_entry(instance, "vkGetPhysicalDeviceSurfaceSupportKHR\0", resolve, context, label);
    if (surface_support == address()) { return result; }
    let surface_capabilities = resolve_surface_entry(instance, "vkGetPhysicalDeviceSurfaceCapabilitiesKHR\0", resolve, context, label);
    if (surface_capabilities == address()) { return result; }
    let surface_formats = resolve_surface_entry(instance, "vkGetPhysicalDeviceSurfaceFormatsKHR\0", resolve, context, label);
    if (surface_formats == address()) { return result; }
    result.create_surface = create_surface;
    result.destroy_surface = destroy_surface;
    result.surface_support = surface_support;
    result.surface_capabilities = surface_capabilities;
    result.surface_formats = surface_formats;
    return result;
}

extern "C" SwapchainStart create_swapchain_resources(
    address vk_instance, address physical, address device, u32 family,
    address hinstance, address hwnd, u32 width, u32 height,
    SurfaceFunctions surface_fns, SwapchainDriver driver) on cpu
    requires nonzero(driver.create_swapchain)
    requires nonzero(driver.swapchain_images)
    requires nonzero(driver.create_semaphore)
    requires nonzero(driver.destroy_semaphore)
    requires nonzero(driver.destroy_swapchain) {
    SwapchainStart result = SwapchainStart(
        0u64, 0u64, 0u64, address(), address(), 0, 0, 0,
        PresentStartStep::CreateSurface, i32(0)
    );
    if (surface_fns.create_surface == address()
        || surface_fns.destroy_surface == address()
        || surface_fns.surface_support == address()
        || surface_fns.surface_capabilities == address()
        || surface_fns.surface_formats == address()) {
        return result;
    }
    let create_surface = unsafe_function<cfn<i32,address,address,address,address>>(surface_fns.create_surface);
    let surface_support = unsafe_function<cfn<i32,address,u32,u64,address>>(surface_fns.surface_support);
    let surface_caps = unsafe_function<cfn<i32,address,u64,address>>(surface_fns.surface_capabilities);
    let surface_formats = unsafe_function<cfn<i32,address,u64,address,address>>(surface_fns.surface_formats);

    let surface_info = VkWin32SurfaceCreateInfo(
        VK_STRUCTURE_TYPE_WIN32_SURFACE_CREATE_INFO_KHR,
        address(),
        0,
        hinstance,
        hwnd
    );
    u64 surface = 0u64;
    i32 status = create_surface(vk_instance, address_of(surface_info), address(), address_of(surface));
    if (status != 0) {
        result.step = PresentStartStep::CreateSurface;
        result.status = status;
        return result;
    }

    u32 supported = 0;
    status = surface_support(physical, family, surface, address_of(supported));
    if (status != 0) {
        rollback_swapchain(vk_instance, device, surface, 0u64, 0u64, address(), address(), 0,
            driver.destroy_semaphore, driver.destroy_swapchain, surface_fns.destroy_surface);
        result.step = PresentStartStep::SurfaceSupport;
        result.status = status;
        return result;
    }
    if (supported == 0) {
        rollback_swapchain(vk_instance, device, surface, 0u64, 0u64, address(), address(), 0,
            driver.destroy_semaphore, driver.destroy_swapchain, surface_fns.destroy_surface);
        result.step = PresentStartStep::UnsupportedQueue;
        return result;
    }

    let caps = VkSurfaceCapabilities(
        0, 0, VkExtent2D(0, 0), VkExtent2D(0, 0), VkExtent2D(0, 0),
        0, 0, 0, 0, 0
    );
    status = surface_caps(physical, surface, address_of(caps));
    if (status != 0) {
        rollback_swapchain(vk_instance, device, surface, 0u64, 0u64, address(), address(), 0,
            driver.destroy_semaphore, driver.destroy_swapchain, surface_fns.destroy_surface);
        result.step = PresentStartStep::SurfaceCapabilities;
        result.status = status;
        return result;
    }
    if ((caps.current.width != 0xffffffff && (caps.current.width != width || caps.current.height != height))
        || width < caps.min_extent.width || height < caps.min_extent.height
        || width > caps.max_extent.width || height > caps.max_extent.height) {
        rollback_swapchain(vk_instance, device, surface, 0u64, 0u64, address(), address(), 0,
            driver.destroy_semaphore, driver.destroy_swapchain, surface_fns.destroy_surface);
        result.actual_width = caps.current.width;
        result.actual_height = caps.current.height;
        result.step = PresentStartStep::ExtentMismatch;
        return result;
    }
    if ((caps.usage & VK_IMAGE_USAGE_TRANSFER_DST_BIT) == 0 || (caps.composite & VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR) == 0) {
        rollback_swapchain(vk_instance, device, surface, 0u64, 0u64, address(), address(), 0,
            driver.destroy_semaphore, driver.destroy_swapchain, surface_fns.destroy_surface);
        result.step = PresentStartStep::SurfaceUsage;
        return result;
    }

    u32 format_count = 0;
    status = surface_formats(physical, surface, address_of(format_count), address());
    if (status != 0) {
        rollback_swapchain(vk_instance, device, surface, 0u64, 0u64, address(), address(), 0,
            driver.destroy_semaphore, driver.destroy_swapchain, surface_fns.destroy_surface);
        result.step = PresentStartStep::SurfaceFormatCount;
        result.status = status;
        return result;
    }
    bool found_format = false;
    if (format_count != 0) {
        let format_buf = HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, u64(format_count) * size_of<VkSurfaceFormat>());
        if (format_buf == address()) {
            rollback_swapchain(vk_instance, device, surface, 0u64, 0u64, address(), address(), 0,
                driver.destroy_semaphore, driver.destroy_swapchain, surface_fns.destroy_surface);
            result.step = PresentStartStep::FormatMemory;
            return result;
        }
        status = surface_formats(physical, surface, address_of(format_count), format_buf);
        if (status != 0) {
            release_heap_block(format_buf);
            rollback_swapchain(vk_instance, device, surface, 0u64, 0u64, address(), address(), 0,
                driver.destroy_semaphore, driver.destroy_swapchain, surface_fns.destroy_surface);
            result.step = PresentStartStep::SurfaceFormats;
            result.status = status;
            return result;
        }
        u32 idx = 0;
        while (idx < format_count) {
            let entry = unsafe_position<VkSurfaceFormat>(
                unsafe_address(address_bits(format_buf) + u64(idx) * size_of<VkSurfaceFormat>())
            );
            if (entry.format == VK_FORMAT_B8G8R8A8_UNORM && entry.color_space == VK_COLOR_SPACE_SRGB_NONLINEAR_KHR) {
                found_format = true;
                break;
            }
            idx += 1;
        }
        release_heap_block(format_buf);
    }
    if (!found_format) {
        rollback_swapchain(vk_instance, device, surface, 0u64, 0u64, address(), address(), 0,
            driver.destroy_semaphore, driver.destroy_swapchain, surface_fns.destroy_surface);
        result.step = PresentStartStep::UnsupportedFormat;
        return result;
    }

    u32 desired_count = caps.min_count + 1;
    if (caps.max_count != 0 && desired_count > caps.max_count) {
        desired_count = caps.max_count;
    }
    let chain_info = VkSwapchainCreateInfo(
        VK_STRUCTURE_TYPE_SWAPCHAIN_CREATE_INFO_KHR,
        address(),
        0,
        surface,
        desired_count,
        VK_FORMAT_B8G8R8A8_UNORM,
        VK_COLOR_SPACE_SRGB_NONLINEAR_KHR,
        VkExtent2D(width, height),
        1,
        VK_IMAGE_USAGE_TRANSFER_DST_BIT,
        0,
        0,
        address(),
        caps.current_transform,
        VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR,
        VK_PRESENT_MODE_FIFO_KHR,
        1,
        0u64
    );
    u64 chain = 0u64;
    status = driver.create_swapchain(device, address_of(chain_info), address(), address_of(chain));
    if (status != 0) {
        rollback_swapchain(vk_instance, device, surface, 0u64, 0u64, address(), address(), 0,
            driver.destroy_semaphore, driver.destroy_swapchain, surface_fns.destroy_surface);
        result.step = PresentStartStep::CreateSwapchain;
        result.status = status;
        return result;
    }

    u32 image_count = 0;
    status = driver.swapchain_images(device, chain, address_of(image_count), address());
    if (status != 0) {
        rollback_swapchain(vk_instance, device, surface, chain, 0u64, address(), address(), 0,
            driver.destroy_semaphore, driver.destroy_swapchain, surface_fns.destroy_surface);
        result.step = PresentStartStep::ImageCount;
        result.status = status;
        return result;
    }
    address images = address();
    address rendered = address();
    if (image_count != 0) {
        let bytes = u64(image_count) * 8u64;
        images = HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, bytes);
        rendered = HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, bytes);
        if (images == address() || rendered == address()) {
            rollback_swapchain(vk_instance, device, surface, chain, 0u64, images, rendered, 0,
                driver.destroy_semaphore, driver.destroy_swapchain, surface_fns.destroy_surface);
            result.step = PresentStartStep::ImageMemory;
            return result;
        }
        status = driver.swapchain_images(device, chain, address_of(image_count), images);
        if (status != 0) {
            rollback_swapchain(vk_instance, device, surface, chain, 0u64, images, rendered, 0,
                driver.destroy_semaphore, driver.destroy_swapchain, surface_fns.destroy_surface);
            result.step = PresentStartStep::Images;
            result.status = status;
            return result;
        }
    }

    let sem_info = VkSemaphoreCreateInfo(VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO, address(), 0);
    u64 acquired = 0u64;
    status = driver.create_semaphore(device, address_of(sem_info), address(), address_of(acquired));
    if (status != 0) {
        rollback_swapchain(vk_instance, device, surface, chain, 0u64, images, rendered, 0,
            driver.destroy_semaphore, driver.destroy_swapchain, surface_fns.destroy_surface);
        result.step = PresentStartStep::AcquireSemaphore;
        result.status = status;
        return result;
    }

    u32 sem_idx = 0;
    while (sem_idx < image_count) {
        u64 sem = 0u64;
        status = driver.create_semaphore(device, address_of(sem_info), address(), address_of(sem));
        if (status != 0) {
            rollback_swapchain(vk_instance, device, surface, chain, acquired, images, rendered, sem_idx,
                driver.destroy_semaphore, driver.destroy_swapchain, surface_fns.destroy_surface);
            result.step = PresentStartStep::RenderSemaphore;
            result.status = status;
            return result;
        }
        let slot = unsafe_address(address_bits(rendered) + u64(sem_idx) * 8u64);
        unsafe_position<u64>(slot) = sem;
        sem_idx += 1;
    }

    result.surface = surface;
    result.chain = chain;
    result.acquired = acquired;
    result.images = images;
    result.rendered = rendered;
    result.image_count = image_count;
    result.step = PresentStartStep::Ready;
    result.status = i32(0);
    return result;
}

extern "C" void free_present_handles(address handles) on cpu {
    release_heap_block(handles);
}

extern "C" AcquireResult acquire_present_image(
    address device, cfn<i32,address,u64,u64,u64,u64,address> acquire_fn,
    u64 chain, u64 timeout, u64 semaphore) on cpu
    requires nonzero(acquire_fn) {
    u32 index = 0;
    let status = acquire_fn(device, chain, timeout, semaphore, 0u64, address_of(index));
    return AcquireResult(index, status);
}

extern "C" void record_present_barrier(
    address commands,
    cfn<void,address,u32,u32,u32,u32,address,u32,address,u32,address> barrier_fn,
    u64 image, u32 to_present) on cpu
    requires nonzero(barrier_fn) {
    let range = VkImageSubresourceRange(1, 0, 1, 0, 1);
    if (to_present == 0) {
        let barrier = VkImageMemoryBarrier(
            VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
            address(),
            0,
            0x1000,
            VK_IMAGE_LAYOUT_UNDEFINED,
            VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
            VK_QUEUE_FAMILY_IGNORED,
            VK_QUEUE_FAMILY_IGNORED,
            image,
            range
        );
        barrier_fn(commands, 1, 0x1000, 0, 0, address(), 0, address(), 1, address_of(barrier));
    } else {
        let barrier = VkImageMemoryBarrier(
            VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
            address(),
            0x1000,
            0,
            VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
            VK_IMAGE_LAYOUT_PRESENT_SRC_KHR,
            VK_QUEUE_FAMILY_IGNORED,
            VK_QUEUE_FAMILY_IGNORED,
            image,
            range
        );
        barrier_fn(commands, 0x1000, 0x2000, 0, 0, address(), 0, address(), 1, address_of(barrier));
    }
}

extern "C" i32 queue_present_image(
    address queue, cfn<i32,address,address> present_fn,
    u64 chain, u32 index, u64 wait_semaphore, u64 fence) on cpu
    requires nonzero(present_fn) {
    let fence_val = fence;
    let fence_info = VkPresentFenceInfo(
        VK_STRUCTURE_TYPE_SWAPCHAIN_PRESENT_FENCE_INFO_EXT,
        address(),
        1,
        address_of(fence_val)
    );
    let wait_val = wait_semaphore;
    let chain_val = chain;
    let index_val = index;
    let next_ptr = fence != 0u64 ? address_of(fence_info) : address();
    let info = VkPresentInfo(
        VK_STRUCTURE_TYPE_PRESENT_INFO_KHR,
        next_ptr,
        1,
        address_of(wait_val),
        1,
        address_of(chain_val),
        address_of(index_val),
        address()
    );
    return present_fn(queue, address_of(info));
}

extern "C" void destroy_present_resources(
    address vk_instance, address device,
    u64 surface, u64 chain, u64 acquired,
    address rendered, u32 rendered_count,
    cfn<void,address,u64,address> destroy_semaphore,
    cfn<void,address,u64,address> destroy_swapchain,
    cfn<void,address,u64,address> destroy_surface) on cpu
    requires nonzero(destroy_semaphore)
    requires nonzero(destroy_swapchain)
    requires nonzero(destroy_surface) {
    if (rendered != address()) {
        u32 index = 0;
        while (index < rendered_count) {
            let slot = unsafe_address(address_bits(rendered) + u64(index) * 8u64);
            let semaphore = unsafe_position<u64>(slot);
            if (semaphore != 0u64) {
                destroy_semaphore(device, semaphore, address());
            }
            index += 1;
        }
    }
    if (acquired != 0u64) {
        destroy_semaphore(device, acquired, address());
    }
    if (chain != 0u64) {
        destroy_swapchain(device, chain, address());
    }
    if (surface != 0u64) {
        destroy_surface(vk_instance, surface, address());
    }
}
