module blink.windows.vulkan_present;

struct DpiContextResult {
    address context;
    u32 os_code;
};

struct SurfaceFunctions {
    address create_surface;
    address destroy_surface;
    address surface_support;
    address surface_capabilities;
    address surface_formats;
};

struct SwapchainDriver {
    cfn<i32,address,address,address,address> create_swapchain;
    cfn<i32,address,u64,address,address> swapchain_images;
    cfn<i32,address,address,address,address> create_semaphore;
    cfn<void,address,u64,address> destroy_semaphore;
    cfn<void,address,u64,address> destroy_swapchain;
};

enum PresentStartStep : u32 {
    Ready = 0;
    CreateSurface = 1;
    SurfaceSupport = 2;
    UnsupportedQueue = 3;
    SurfaceCapabilities = 4;
    ExtentMismatch = 5;
    SurfaceUsage = 6;
    SurfaceFormatCount = 7;
    FormatMemory = 8;
    SurfaceFormats = 9;
    UnsupportedFormat = 10;
    CreateSwapchain = 11;
    ImageCount = 12;
    ImageMemory = 13;
    Images = 14;
    AcquireSemaphore = 15;
    RenderSemaphore = 16;
};

struct SwapchainStart {
    u64 surface;
    u64 chain;
    u64 acquired;
    address images;
    address rendered;
    u32 image_count;
    u32 actual_width;
    u32 actual_height;
    PresentStartStep step;
    i32 status;
};

struct AcquireResult {
    u32 index;
    i32 status;
};

extern "C" DpiContextResult window_dpi_context(address window) on cpu;
extern "C" DpiContextResult enter_dpi_context(address context) on cpu;
extern "C" void restore_dpi_context(address previous) on cpu;

extern "C" SurfaceFunctions load_surface_functions(address instance,
    cfn<address,address,address> resolve, address context,
    cfn<void,address,address,u64> label) on cpu
    requires nonzero(resolve) requires nonzero(label);

extern "C" SwapchainStart create_swapchain_resources(
    address vk_instance, address physical, address device, u32 family,
    address hinstance, address hwnd, u32 width, u32 height,
    SurfaceFunctions surface_fns, SwapchainDriver driver) on cpu
    requires nonzero(driver.create_swapchain)
    requires nonzero(driver.swapchain_images)
    requires nonzero(driver.create_semaphore)
    requires nonzero(driver.destroy_semaphore)
    requires nonzero(driver.destroy_swapchain);

extern "C" void free_present_handles(address handles) on cpu;

extern "C" AcquireResult acquire_present_image(
    address device, cfn<i32,address,u64,u64,u64,u64,address> acquire_fn,
    u64 chain, u64 timeout, u64 semaphore) on cpu
    requires nonzero(acquire_fn);

extern "C" void record_present_barrier(
    address commands,
    cfn<void,address,u32,u32,u32,u32,address,u32,address,u32,address> barrier_fn,
    u64 image, u32 to_present) on cpu
    requires nonzero(barrier_fn);

extern "C" i32 queue_present_image(
    address queue, cfn<i32,address,address> present_fn,
    u64 chain, u32 index, u64 wait_semaphore, u64 fence) on cpu
    requires nonzero(present_fn);

extern "C" void destroy_present_resources(
    address vk_instance, address device,
    u64 surface, u64 chain, u64 acquired,
    address rendered, u32 rendered_count,
    cfn<void,address,u64,address> destroy_semaphore,
    cfn<void,address,u64,address> destroy_swapchain,
    cfn<void,address,u64,address> destroy_surface) on cpu
    requires nonzero(destroy_semaphore)
    requires nonzero(destroy_swapchain)
    requires nonzero(destroy_surface);
