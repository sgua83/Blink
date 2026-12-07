use super::*;
use super::execution::NativeFence;
use std::{collections::VecDeque, rc::Weak, task::Poll};

#[repr(C)]
#[derive(Clone, Copy)]
pub(super) struct Extent2D {
    width: u32,
    height: u32,
}
#[repr(C)]
pub(super) struct SwapchainCreateInfo {
    _opaque: [u8; 0],
}
#[repr(C)]
pub(super) struct SemaphoreCreateInfo {
    _opaque: [u8; 0],
}
#[repr(C)]
pub(super) struct PresentInfo {
    _opaque: [u8; 0],
}

#[repr(C)]
struct DpiContextResult {
    context: *mut c_void,
    os_code: u32,
}
#[repr(C)]
#[derive(Clone, Copy)]
struct SurfaceFunctions {
    create_surface: *const c_void,
    destroy_surface: *const c_void,
    surface_support: *const c_void,
    surface_capabilities: *const c_void,
    surface_formats: *const c_void,
}
#[repr(C)]
struct SwapchainDriver {
    create_swapchain: unsafe extern "system" fn(VkDevice, *const SwapchainCreateInfo, *const c_void, *mut u64) -> i32,
    swapchain_images: unsafe extern "system" fn(VkDevice, u64, *mut u32, *mut u64) -> i32,
    create_semaphore: unsafe extern "system" fn(VkDevice, *const SemaphoreCreateInfo, *const c_void, *mut u64) -> i32,
    destroy_semaphore: unsafe extern "system" fn(VkDevice, u64, *const c_void),
    destroy_swapchain: unsafe extern "system" fn(VkDevice, u64, *const c_void),
}
#[repr(u32)]
#[allow(dead_code)] // Produced by blink.windows.vulkan_present.
enum PresentStartStep {
    Ready,
    CreateSurface,
    SurfaceSupport,
    UnsupportedQueue,
    SurfaceCapabilities,
    ExtentMismatch,
    SurfaceUsage,
    SurfaceFormatCount,
    FormatMemory,
    SurfaceFormats,
    UnsupportedFormat,
    CreateSwapchain,
    ImageCount,
    ImageMemory,
    Images,
    AcquireSemaphore,
    RenderSemaphore,
}
#[repr(C)]
struct SwapchainStart {
    surface: u64,
    chain: u64,
    acquired: u64,
    images: *mut u64,
    rendered: *mut u64,
    image_count: u32,
    actual_width: u32,
    actual_height: u32,
    step: PresentStartStep,
    status: i32,
}
#[repr(C)]
struct AcquireResult {
    index: u32,
    status: i32,
}

unsafe extern "C" {
    #[link_name = "blink.windows.vulkan_present::window_dpi_context"]
    fn window_dpi_context(window: *mut c_void) -> DpiContextResult;
    #[link_name = "blink.windows.vulkan_present::enter_dpi_context"]
    fn enter_dpi_context(context: *mut c_void) -> DpiContextResult;
    #[link_name = "blink.windows.vulkan_present::restore_dpi_context"]
    fn restore_dpi_context(previous: *mut c_void);
    #[link_name = "blink.windows.vulkan_present::load_surface_functions"]
    fn load_surface_functions(
        instance: VkInstance,
        resolve: Gipa,
        context: *mut c_void,
        label: unsafe extern "C" fn(*mut c_void, *const u8, u64),
    ) -> SurfaceFunctions;
    #[link_name = "blink.windows.vulkan_present::create_swapchain_resources"]
    fn create_swapchain_resources(
        vk_instance: VkInstance,
        physical: VkPhysicalDevice,
        device: VkDevice,
        family: u32,
        hinstance: *mut c_void,
        hwnd: *mut c_void,
        width: u32,
        height: u32,
        surface_fns: SurfaceFunctions,
        driver: SwapchainDriver,
    ) -> SwapchainStart;
    #[link_name = "blink.windows.vulkan_present::free_present_handles"]
    fn free_present_handles(handles: *mut u64);
    #[link_name = "blink.windows.vulkan_present::acquire_present_image"]
    fn acquire_present_image(
        device: VkDevice,
        acquire_fn: unsafe extern "system" fn(VkDevice, u64, u64, u64, VkFence, *mut u32) -> i32,
        chain: u64,
        timeout: u64,
        semaphore: u64,
    ) -> AcquireResult;
    #[link_name = "blink.windows.vulkan_present::record_present_barrier"]
    fn record_present_barrier(
        commands: VkCommandBuffer,
        barrier_fn: commands::Barrier,
        image: u64,
        to_present: u32,
    );
    #[link_name = "blink.windows.vulkan_present::queue_present_image"]
    fn queue_present_image(
        queue: VkQueue,
        present_fn: unsafe extern "system" fn(VkQueue, *const PresentInfo) -> i32,
        chain: u64,
        index: u32,
        wait_semaphore: u64,
        fence: VkFence,
    ) -> i32;
    #[link_name = "blink.windows.vulkan_present::destroy_present_resources"]
    fn destroy_present_resources(
        vk_instance: VkInstance,
        device: VkDevice,
        surface: u64,
        chain: u64,
        acquired: u64,
        rendered: *const u64,
        rendered_count: u32,
        destroy_semaphore: unsafe extern "system" fn(VkDevice, u64, *const c_void),
        destroy_swapchain: unsafe extern "system" fn(VkDevice, u64, *const c_void),
        destroy_surface: *const c_void,
    );
}

// WSI必须在该真实窗口的DPI上下文调用；离开操作后归还调用线程的原上下文。
struct WindowDpi(*mut c_void);
impl WindowDpi {
    fn enter(context: *mut c_void) -> Result<Self> {
        let entered = unsafe { enter_dpi_context(context) };
        if entered.context.is_null() {
            return Err(std::io::Error::from_raw_os_error(entered.os_code as i32).into());
        }
        Ok(Self(entered.context))
    }
}
impl Drop for WindowDpi {
    fn drop(&mut self) {
        unsafe { restore_dpi_context(self.0) };
    }
}

/// 两者均成功取得并提交图像；Suboptimal保留WSI报告的非最优表面事实。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PresentStatus {
    Optimal,
    Suboptimal,
}
impl PresentStatus {
    fn read(code: i32, operation: &str) -> Result<Self> {
        match code {
            0 => Ok(Self::Optimal),
            1000001003 => Ok(Self::Suboptimal),
            _ => Err(error(format!("{operation} 返回 VkResult {code}"))),
        }
    }
}

enum Acquisition {
    Idle,
    Acquired,
    CopyPending(Rc<Execution>),
    Failed(Option<Weak<Execution>>),
}

enum PresentCompletion {
    NoPresent,
    Unfenced,
    Fenced(VecDeque<NativeFence>),
}

struct PresentCopy {
    index: u32,
    acquired: PresentStatus,
    execution: Rc<Execution>,
}

pub struct Swapchain {
    window_dpi: *mut c_void,
    extent: Extent2D,
    inner: Rc<Inner>,
    functions: PresentFunctions,
    surface: u64,
    destroy_surface: *const c_void,
    chain: u64,
    images: Vec<u64>,
    acquired: u64,
    rendered: Vec<u64>,
    acquisition: Acquisition,
    presentation: PresentCompletion,
}
impl Device {
    /// 窗口必须在 Swapchain 析构之后销毁；调用者拥有原生窗口生命周期。
    /// 设备通过 Device::with_presentation 创建，明确启用窗口呈现扩展。
    pub unsafe fn swapchain(
        &self,
        instance: *mut c_void,
        window: *mut c_void,
        width: u32,
        height: u32,
    ) -> Result<Swapchain> {
        self.inner.active_sequence()?;
        unsafe {
            let dpi = window_dpi_context(window);
            if dpi.context.is_null() {
                return Err(std::io::Error::from_raw_os_error(dpi.os_code as i32).into());
            }
            let window_dpi = dpi.context;
            let _dpi = WindowDpi::enter(window_dpi)?;
            width
                .checked_mul(height)
                .ok_or_else(|| error("呈现图像超出当前 dataset 的 u32 寻址能力"))?;
            let owner = &self.inner.owner._instance;
            let vk_instance = owner.instance;
            let library = &owner.library;
            let get = library.get(vk_instance, c"vkGetDeviceProcAddr")?;
            let functions = PresentFunctions::load(self.inner.owner.device, get)?;
            let mut missing = String::new();
            unsafe extern "C" fn record_missing(context: *mut c_void, bytes: *const u8, length: u64) {
                let text = unsafe { std::slice::from_raw_parts(bytes, length as usize) };
                unsafe { &mut *context.cast::<String>() }.push_str(&String::from_utf8_lossy(text));
            }
            let surface_fns = load_surface_functions(
                vk_instance,
                library.gipa,
                (&raw mut missing).cast(),
                record_missing,
            );
            if surface_fns.create_surface.is_null() {
                return Err(error(format!("Vulkan 缺少入口 {missing}")));
            }
            let driver = SwapchainDriver {
                create_swapchain: functions.vkCreateSwapchainKHR,
                swapchain_images: functions.vkGetSwapchainImagesKHR,
                create_semaphore: functions.vkCreateSemaphore,
                destroy_semaphore: functions.vkDestroySemaphore,
                destroy_swapchain: functions.vkDestroySwapchainKHR,
            };
            let start = create_swapchain_resources(
                vk_instance,
                self.inner.physical,
                self.inner.owner.device,
                self.inner.family,
                instance,
                window,
                width,
                height,
                surface_fns,
                driver,
            );
            match start.step {
                PresentStartStep::Ready => {}
                PresentStartStep::CreateSurface => check(start.status, "vkCreateWin32SurfaceKHR")?,
                PresentStartStep::SurfaceSupport => check(start.status, "vkGetPhysicalDeviceSurfaceSupportKHR")?,
                PresentStartStep::UnsupportedQueue => return Err(error("选定计算队列不能呈现到目标窗口")),
                PresentStartStep::SurfaceCapabilities => check(start.status, "vkGetPhysicalDeviceSurfaceCapabilitiesKHR")?,
                PresentStartStep::ExtentMismatch => {
                    return Err(error(format!(
                        "窗口表面不是要求的 {width}x{height}，实际 {}x{}",
                        start.actual_width, start.actual_height
                    )));
                }
                PresentStartStep::SurfaceUsage => return Err(error("表面缺少传输目标或不透明合成能力")),
                PresentStartStep::SurfaceFormatCount => check(start.status, "vkGetPhysicalDeviceSurfaceFormatsKHR(count)")?,
                PresentStartStep::FormatMemory | PresentStartStep::ImageMemory => {
                    return Err(error("交换链原生列表内存分配失败"));
                }
                PresentStartStep::SurfaceFormats => check(start.status, "vkGetPhysicalDeviceSurfaceFormatsKHR")?,
                PresentStartStep::UnsupportedFormat => return Err(error("目标表面需要 BGRA8_UNORM 与 SRGB_NONLINEAR")),
                PresentStartStep::CreateSwapchain => {
                    check(self.inner.observe_device_loss(start.status), "vkCreateSwapchainKHR")?;
                }
                PresentStartStep::ImageCount => check(start.status, "vkGetSwapchainImagesKHR(count)")?,
                PresentStartStep::Images => check(start.status, "vkGetSwapchainImagesKHR")?,
                PresentStartStep::AcquireSemaphore => check(start.status, "vkCreateSemaphore(acquire)")?,
                PresentStartStep::RenderSemaphore => check(start.status, "vkCreateSemaphore(present)")?,
            }
            let count = start.image_count as usize;
            let images = if count == 0 || start.images.is_null() {
                Vec::new()
            } else {
                std::slice::from_raw_parts(start.images, count).to_vec()
            };
            let rendered = if count == 0 || start.rendered.is_null() {
                Vec::new()
            } else {
                std::slice::from_raw_parts(start.rendered, count).to_vec()
            };
            free_present_handles(start.images);
            free_present_handles(start.rendered);
            Ok(Swapchain {
                window_dpi,
                extent: Extent2D { width, height },
                inner: self.inner.clone(),
                functions,
                surface: start.surface,
                destroy_surface: surface_fns.destroy_surface,
                chain: start.chain,
                images,
                acquired: start.acquired,
                rendered,
                acquisition: Acquisition::Idle,
                presentation: if self.inner.present_fences {
                    PresentCompletion::Fenced(VecDeque::new())
                } else {
                    PresentCompletion::NoPresent
                },
            })
        }
    }
}
impl Swapchain {
    /// 同步呈现；返回前已提交的源图像拷贝结束对借用的使用。
    pub fn present(&mut self, display: &GpuDataset) -> Result<PresentStatus> {
        self.ready_for_acquire(true)?;
        let _dpi = WindowDpi::enter(self.window_dpi)?;
        let Poll::Ready(copy) = self.submit_copy(display, u64::MAX)? else {
            return Err(error("无限等待的呈现图像获取未完成"));
        };
        let presented = self.queue_present(copy.index, copy.acquired);
        let copied = copy.execution.wait();
        // The borrowed display must outlive the copy, including a nonterminal wait error.
        drop(copy.execution);
        let status = presented?;
        self.acquisition = Acquisition::Idle;
        copied?;
        Ok(status)
    }
    /// 只在原acquire信号量已消费且交换链图像可用时提交；Pending不提交或改写输入。
    /// Ready表示已排入呈现；拷贝沿display的真实最后使用点完成，不表示已经上屏。
    /// 已入队的拷贝在呈现报错时同样更新display的最后使用点。
    pub fn try_present(&mut self, display: &mut GpuDataset) -> Result<Poll<PresentStatus>> {
        if !self.ready_for_acquire(false)? {
            return Ok(Poll::Pending);
        }
        let _dpi = WindowDpi::enter(self.window_dpi)?;
        let Poll::Ready(copy) = self.submit_copy(display, 0)? else {
            return Ok(Poll::Pending);
        };
        display.used_by_image_copy(copy.execution.clone());
        let status = self.queue_present(copy.index, copy.acquired)?;
        self.acquisition = Acquisition::CopyPending(copy.execution);
        Ok(Poll::Ready(status))
    }
    fn ready_for_acquire(&mut self, wait: bool) -> Result<bool> {
        match &self.acquisition {
            Acquisition::Idle => Ok(true),
            Acquisition::CopyPending(previous) => {
                if wait {
                    previous.wait()?;
                } else if !previous.is_complete()? {
                    return Ok(false);
                }
                self.acquisition = Acquisition::Idle;
                Ok(true)
            }
            Acquisition::Acquired | Acquisition::Failed(_) => Err(error("交换链在取得图像后呈现失败，须结束并重新创建")),
        }
    }
    fn submit_copy(
        &mut self,
        display: &GpuDataset,
        timeout: u64,
    ) -> Result<Poll<PresentCopy>> {
        if !Rc::ptr_eq(&self.inner, &display.allocation.inner)
            || display.count != self.extent.width * self.extent.height
            || display.stride != 4
        {
            return Err(error(
                "呈现输入必须是同设备上与交换链尺寸一致的完整 BGRA8 数据",
            ));
        }
        self.inner.active_sequence()?;
        unsafe {
            let acquire = acquire_present_image(
                self.inner.owner.device,
                self.functions.vkAcquireNextImageKHR,
                self.chain,
                timeout,
                self.acquired,
            );
            let result = self.inner.observe_device_loss(acquire.status);
            if result == 1 || result == 2 {
                return Ok(Poll::Pending);
            }
            let acquired = PresentStatus::read(result, "vkAcquireNextImageKHR")?;
            let index = acquire.index;
            self.acquisition = Acquisition::Acquired;
            let previous = Execution::prepare_one(display.dependency())?;
            let commands = Commands::new(self.inner.clone())?;
            commands.barrier(
                display.producer.stage(),
                0x1000,
                display.producer.access(),
                0x800,
            );
            let image = self.images[index as usize];
            record_present_barrier(commands.raw(), self.inner.functions.vkCmdPipelineBarrier, image, 0);
            let mut source_pages = Vec::new();
            commands.copy_dataset_to_image(
                display, image, 0, [self.extent.width, self.extent.height], 0, self.extent.width, &mut source_pages,
            );
            record_present_barrier(commands.raw(), self.inner.functions.vkCmdPipelineBarrier, image, 1);
            let signal = self.rendered[index as usize];
            let execution = Execution::submit_with(
                ExecutionResources::Present { commands, _source_pages: source_pages },
                previous.cloned().map_or_else(Dependencies::default, Dependencies::single),
                &[self.acquired],
                &[0x1000],
                &[signal],
            )?;
            // The accepted copy owns the wait on the acquire semaphore.
            self.acquisition = Acquisition::Failed(
                (!matches!(self.presentation, PresentCompletion::Unfenced))
                    .then(|| Rc::downgrade(&execution)),
            );
            Ok(Poll::Ready(PresentCopy { index, acquired, execution }))
        }
    }
    fn queue_present(&mut self, index: u32, acquired: PresentStatus) -> Result<PresentStatus> {
        let next_fence = match &mut self.presentation {
            PresentCompletion::Fenced(pending) => Some(take_present_fence(&self.inner, pending)?),
            PresentCompletion::NoPresent | PresentCompletion::Unfenced => None,
        };
        let fence = next_fence.as_ref().map_or(0, NativeFence::handle);
        let result = unsafe {
            queue_present_image(
                self.inner.queue,
                self.functions.vkQueuePresentKHR,
                self.chain,
                index,
                self.rendered[index as usize],
                fence,
            )
        };
        let result = self.inner.observe_device_loss(result);
        // These rejection results still enqueue the wait on the copy signal.
        if matches!(result, 0 | 1000001003 | -1000000000 | -1000001004 | -1000255000 | -1000208000) {
            if let (PresentCompletion::Fenced(pending), Some(fence)) = (&mut self.presentation, next_fence) {
                pending.push_back(fence);
            } else {
                self.presentation = PresentCompletion::Unfenced;
            }
            self.acquisition = Acquisition::Failed(None);
        } else if let Some(fence) = next_fence {
            fence.release(&self.inner);
        }
        let queued = PresentStatus::read(result, "vkQueuePresentKHR")?;
        if acquired == PresentStatus::Suboptimal {
            Ok(acquired)
        } else {
            Ok(queued)
        }
    }
}

fn take_present_fence(inner: &Inner, pending: &mut VecDeque<NativeFence>) -> Result<NativeFence> {
    if let Some(oldest) = pending.front() {
        if oldest.poll(inner, "vkGetFenceStatus(present)")? {
            let oldest = pending.pop_front().unwrap();
            let reset = oldest.reset(inner);
            if let Err(error) = check(inner.observe_device_loss(reset), "vkResetFences(present)") {
                oldest.release(inner);
                return Err(error);
            }
            return Ok(oldest);
        }
    }
    pending.try_reserve(1)?;
    NativeFence::new(inner)
}

fn wait_present_fence(inner: &Inner, fence: &NativeFence) {
    let result = fence.wait(inner);
    if !matches!(result, 0 | -4) {
        eprintln!("呈现资源终止：vkWaitForFences={result}");
        std::process::abort();
    }
}

impl Drop for Swapchain {
    fn drop(&mut self) {
        let needs_idle = matches!(self.presentation, PresentCompletion::Unfenced);
        unsafe {
            let f = &self.functions;
            let d = self.inner.owner.device;
            if matches!(self.acquisition, Acquisition::Acquired) && !self.inner.queue_lost() {
                // No copy reached the queue. Finish the outstanding WSI signal before destroying it.
                let stage = 1;
                let submit = CommandBatch::drain(&self.acquired, &stage);
                if !needs_idle {
                    let completion = self.inner.next_submission().and_then(|next| {
                        Completion::submit(self.inner.clone(), next, Some(&submit))
                    });
                    match completion {
                        Ok(completion) => completion.finish_for_drop(),
                        Err(error) if !self.inner.queue_lost() => {
                            eprintln!("窗口获取信号量无法结束：{error}");
                            std::process::abort();
                        }
                        Err(_) => {}
                    }
                } else {
                    let result = self.inner.submit_queue(0, Some(&submit));
                    if !matches!(result, 0 | -4) {
                        eprintln!("窗口获取信号量无法结束：vkQueueSubmit={result}");
                        std::process::abort();
                    }
                }
            }
            if needs_idle {
                self.inner.wait_idle_for_release();
            } else {
                if let PresentCompletion::Fenced(pending) = &mut self.presentation {
                    // The last present fence covers earlier presents to this chain on the same queue.
                    if !self.inner.queue_lost()
                        && let Some(last) = pending.back()
                    {
                        wait_present_fence(&self.inner, last);
                    }
                    for fence in pending.drain(..) {
                        fence.release(&self.inner);
                    }
                }
                if let Acquisition::Failed(Some(copy)) = &self.acquisition
                    && let Some(copy) = copy.upgrade()
                {
                    copy.point.finish_for_drop();
                }
            }
            destroy_present_resources(
                self.inner.owner._instance.instance,
                d,
                self.surface,
                self.chain,
                self.acquired,
                self.rendered.as_ptr(),
                self.rendered.len() as u32,
                f.vkDestroySemaphore,
                f.vkDestroySwapchainKHR,
                self.destroy_surface,
            );
        }
    }
}
