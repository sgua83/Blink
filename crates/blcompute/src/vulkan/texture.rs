//! 纹理图像、视图和采样器。复制及采样命令持有各自使用的原生资源。
use super::*;
use crate::texture::{mip_extent, mip_level_count};
#[repr(C)]
#[derive(Clone, Copy)]
pub(super) struct Subresource {
    pub(super) aspect: u32,
    pub(super) mip: u32,
    pub(super) base_layer: u32,
    pub(super) layers: u32,
}
#[repr(C)]
pub(super) struct BufferImageCopy {
    pub(super) offset: u64,
    pub(super) row_length: u32,
    pub(super) image_height: u32,
    pub(super) subresource: Subresource,
    pub(super) image_offset: [i32; 3],
    pub(super) extent: VkExtent3D,
}
#[repr(C)]
struct StagedImageMip {
    extent: VkExtent3D,
    offset: u64,
    bytes: u64,
}

unsafe extern "C-unwind" {
    #[link_name = "codec.type_layout::staged_image_mips"]
    fn staged_image_mips(
        base: VkExtent3D, levels: u32, texel_bytes: u64, alignment: u32, context: *mut c_void,
        record: unsafe extern "C-unwind" fn(*mut c_void, u32, StagedImageMip),
    ) -> u64;
}

struct MipCopies {
    range: SubresourceRange,
    regions: Vec<BufferImageCopy>,
    payloads: Vec<usize>,
}

unsafe extern "C-unwind" fn record_mip_copy(context: *mut c_void, mip: u32, plan: StagedImageMip) {
    let copies = unsafe { &mut *context.cast::<MipCopies>() };
    copies.regions.push(BufferImageCopy {
        offset: plan.offset,
        row_length: 0,
        image_height: 0,
        subresource: Subresource {
            aspect: copies.range.aspect, mip: copies.range.base_mip + mip,
            base_layer: copies.range.base_layer, layers: copies.range.layers,
        },
        image_offset: [0; 3],
        extent: plan.extent,
    });
    copies.payloads.push(plan.bytes as usize);
}

fn mip_copies(dimensions: [u32; 3], range: SubresourceRange, texel_bytes: u64) -> (MipCopies, u64) {
    let mut copies = MipCopies {
        range,
        regions: Vec::with_capacity(range.levels as usize),
        payloads: Vec::with_capacity(range.levels as usize),
    };
    let [width, height, depth] = dimensions;
    let bytes = unsafe {
        staged_image_mips(VkExtent3D { width, height, depth }, range.levels, texel_bytes, 4,
            std::ptr::from_mut(&mut copies).cast(), record_mip_copy)
    };
    (copies, bytes)
}
#[repr(C)]
#[derive(Clone, Copy)]
pub(super) struct SubresourceRange {
    pub(super) aspect: u32,
    pub(super) base_mip: u32,
    pub(super) levels: u32,
    pub(super) base_layer: u32,
    pub(super) layers: u32,
}
impl SubresourceRange {
    fn color(base_mip: u32, levels: u32) -> Self {
        Self { aspect: 1, base_mip, levels, base_layer: 0, layers: 1 }
    }
}
#[repr(C)]
pub(super) struct ImageBarrier {
    pub(super) kind: u32,
    pub(super) next: *const c_void,
    pub(super) source_access: u32,
    pub(super) target_access: u32,
    pub(super) old_layout: u32,
    pub(super) new_layout: u32,
    pub(super) source_family: u32,
    pub(super) target_family: u32,
    pub(super) image: u64,
    pub(super) range: SubresourceRange,
}

pub(super) type ImageMemoryRequirements = unsafe extern "system" fn(VkDevice, u64, *mut c_void);

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub(super) struct SamplerSlot {
    sampler: u64,
    users: u64,
}

pub(super) type SamplerCache = [SamplerSlot; 8];

type FormatProperties = unsafe extern "system" fn(VkPhysicalDevice, u32, *mut c_void);
type ImageProperties = unsafe extern "system" fn(VkPhysicalDevice, u32, u32, u32, u32, u32, *mut c_void) -> i32;

#[repr(C)]
struct ImageRequest {
    extent: VkExtent3D,
    dimensions: u32,
    format: u32,
    mips: u32,
    repeat_axes: u32,
    usage: TextureUsage,
}

#[repr(C)]
struct ImageMemoryTypes {
    records: *const VkMemoryType,
    count: u32,
}

#[repr(C)]
struct ImageStorage {
    image: u64,
    memory: u64,
    bytes: u64,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct ImageSampling {
    view: u64,
    sampler: u64,
    slot: u32,
}

#[repr(C)]
struct SampledViewRequest {
    image: u64,
    dimensions: u32,
    format: u32,
    base_mip: u32,
    mips: u32,
    repeat_axes: u32,
}

#[repr(C)]
struct SampledViewDriver {
    create_view: CreateVulkanObject,
    create_sampler: CreateVulkanObject,
    destroy_view: DestroyVulkanObject,
}

#[repr(C)]
struct SampledViewStart {
    sampling: ImageSampling,
    failure: u32,
    status: i32,
}

#[repr(C)]
struct ImageRelease {
    destroy: DestroyVulkanObject,
    free: DestroyVulkanObject,
}

#[repr(C)]
struct SamplingRelease {
    destroy_view: DestroyVulkanObject,
    destroy_sampler: DestroyVulkanObject,
}

#[repr(C)]
struct ImageDriver {
    format_properties: FormatProperties,
    image_properties: ImageProperties,
    create_image: CreateVulkanObject,
    memory_requirements: ImageMemoryRequirements,
    allocate: unsafe extern "system" fn(VkDevice, *const VkMemoryAllocateInfo, *const c_void, *mut VkDeviceMemory) -> i32,
    bind: unsafe extern "system" fn(VkDevice, u64, VkDeviceMemory, u64) -> i32,
    create_view: CreateVulkanObject,
    create_sampler: CreateVulkanObject,
    image_release: ImageRelease,
    sampling_release: SamplingRelease,
}

#[repr(C)]
struct ImageStart {
    storage: ImageStorage,
    sampling: ImageSampling,
    failure: u32,
    status: i32,
}

unsafe extern "C" {
    #[link_name = "blink.windows.vulkan_images::create_image"]
    fn create_image(physical: VkPhysicalDevice, device: VkDevice, samplers: *mut SamplerSlot,
        request: ImageRequest, memory: ImageMemoryTypes, driver: ImageDriver) -> ImageStart;
    #[link_name = "blink.windows.vulkan_images::create_sampled_view"]
    fn create_sampled_view(device: VkDevice, samplers: *mut SamplerSlot,
        request: SampledViewRequest, driver: SampledViewDriver) -> SampledViewStart;
    #[link_name = "blink.windows.vulkan_images::release_image_storage"]
    fn release_image_storage(device: VkDevice, storage: ImageStorage, release: ImageRelease);
    #[link_name = "blink.windows.vulkan_images::release_image_sampling"]
    fn release_image_sampling(device: VkDevice, samplers: *mut SamplerSlot, sampling: ImageSampling, release: SamplingRelease);
}

#[repr(C)]
pub(super) struct DescriptorImageInfo {
    sampler: u64,
    view: u64,
    layout: u32,
}
pub(super) struct Storage {
    inner: Rc<Inner>,
    image: u64,
    memory: u64,
    allocated_bytes: u64,
    usage: TextureUsage,
}
pub(super) struct ImageView {
    storage: Rc<Storage>,
    sampling: ImageSampling,
    range: SubresourceRange,
}

impl Drop for ImageView {
    fn drop(&mut self) {
        let inner = &self.storage.inner;
        let functions = &inner.functions;
        let release = SamplingRelease { destroy_view: functions.vkDestroyImageView,
            destroy_sampler: functions.vkDestroySampler };
        let mut cache = inner.samplers.borrow_mut();
        unsafe { release_image_sampling(inner.owner.device, cache.as_mut_ptr(), self.sampling, release) };
    }
}

struct SampledImage {
    view: Rc<ImageView>,
    dimensions: [u32; 3],
    format: crate::TextureFormat,
}
struct Image {
    dimensions: [u32; 3],
    format: crate::TextureFormat,
    produced: Rc<Execution>,
}
/// 一个既有二维mip在原GPU数据集中的记录布局；每条记录是一份已编码texel。
#[derive(Clone, Copy, Debug)]
pub struct TextureCopyLevel {
    pub source: usize,
    pub offset: u64,
    pub row_stride: u32,
}
/// 创建二维图像时选择的 GPU 用途。两种图像均可采样和显式复制。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u32)]
pub enum TextureUsage {
    Sampled = 0,
    SampledStorage = 1,
}
impl TextureUsage {
    fn shader_layout(self) -> u32 {
        match self {
            Self::Sampled => 5,
            Self::SampledStorage => 1,
        }
    }
    fn shader_access(self) -> u32 {
        match self {
            Self::Sampled => 0x20,
            Self::SampledStorage => 0x60,
        }
    }
}
#[derive(Clone)]
pub struct Texture<const D: usize = 2>(Rc<Image>, Rc<ImageView>, Option<NonZeroU32>);
impl<const D: usize> Texture<D> {
    pub fn format(&self) -> crate::TextureFormat {
        self.0.format
    }
    pub fn address(&self) -> [crate::TextureAddress; D] {
        std::array::from_fn(|axis| {
            if self.1.sampling.slot & (1 << axis) == 0 {
                crate::TextureAddress::Clamp
            } else {
                crate::TextureAddress::Repeat
            }
        })
    }
    pub fn dimensions(&self) -> [u32; D] {
        let extent = self.extent();
        std::array::from_fn(|axis| extent[axis])
    }
    fn extent(&self) -> [u32; 3] {
        mip_extent(self.0.dimensions, self.1.range.base_mip)
    }
    pub fn mip_count(&self) -> u32 {
        self.1.range.levels
    }
    pub fn allocated_bytes(&self) -> u64 {
        self.1.storage.allocated_bytes
    }
    /// 只观察本张图像的生产复制，不代表后续采样消费者已经完成。
    pub fn is_complete(&self) -> Result<bool> {
        self.0.produced.is_complete()
    }
    pub fn wait(&self) -> Result<()> {
        self.0.produced.wait()
    }
    pub(super) fn produced(&self) -> &Rc<Execution> {
        &self.0.produced
    }
    pub(super) fn belongs_to(&self, inner: &Rc<Inner>) -> bool {
        Rc::ptr_eq(&self.1.storage.inner, inner)
    }
}
impl Texture<2> {
    /// 借用同一图像创建指定 mip 的采样视图。mip 相对当前视图编号。
    pub fn sampled_mip(&self, mip: u32) -> Result<Self> {
        if mip >= self.1.range.levels {
            return Err(error("采样绑定的 mip 超出图像范围"));
        }
        let storage = &self.1.storage;
        let inner = &storage.inner;
        let functions = &inner.functions;
        let range = SubresourceRange::color(self.1.range.base_mip + mip, 1);
        let request = SampledViewRequest {
            image: storage.image,
            dimensions: 2,
            format: self.0.format as u32,
            base_mip: range.base_mip,
            mips: range.levels,
            repeat_axes: self.1.sampling.slot,
        };
        let driver = SampledViewDriver {
            create_view: functions.vkCreateImageView,
            create_sampler: functions.vkCreateSampler,
            destroy_view: functions.vkDestroyImageView,
        };
        let started = unsafe { create_sampled_view(inner.owner.device,
            inner.samplers.borrow_mut().as_mut_ptr(), request, driver) };
        let operation = if started.failure == 9 { "vkCreateSampler" } else { "vkCreateImageView" };
        check(started.status, operation)?;
        let view = Rc::new(ImageView { storage: storage.clone(), sampling: started.sampling, range });
        Ok(Self(self.0.clone(), view, None))
    }

    /// 单个可写 mip 的逻辑行宽按 texel 计，最多为本视图的物理宽度。
    pub fn with_storage_row_width(&self, width: NonZeroU32) -> Result<Self> {
        if width.get() > self.extent()[0] {
            return Err(error("可写纹理的逻辑行宽超过物理 mip 宽度"));
        }
        Ok(Self(self.0.clone(), self.1.clone(), Some(width)))
    }
}
/// 提交输入保留原图像所有者；不同维度不会改变同一图像的身份。
#[derive(Clone)]
pub enum TextureInput { D2(Texture), D3(Texture<3>) }
impl From<Texture> for TextureInput { fn from(value: Texture) -> Self { Self::D2(value) } }
impl From<Texture<3>> for TextureInput { fn from(value: Texture<3>) -> Self { Self::D3(value) } }
impl TextureInput {
    pub(super) fn format(&self) -> crate::TextureFormat {
        match self {
            Self::D2(t) => t.format(),
            Self::D3(t) => t.format(),
        }
    }
    pub fn dimension(&self) -> blanguage::ast::TextureDimension {
        match self {
            Self::D2(_) => blanguage::ast::TextureDimension::D2,
            Self::D3(_) => blanguage::ast::TextureDimension::D3,
        }
    }
    pub(super) fn produced(&self) -> &Rc<Execution> {
        match self {
            Self::D2(t) => t.produced(),
            Self::D3(t) => t.produced(),
        }
    }
    pub(super) fn belongs_to(&self, inner: &Rc<Inner>) -> bool {
        Rc::ptr_eq(&self.view().storage.inner, inner)
    }
    pub(super) fn storage_row_width(&self) -> u32 {
        match self {
            Self::D2(texture) => texture.2.map_or_else(|| texture.dimensions()[0], NonZeroU32::get),
            Self::D3(texture) => texture.dimensions()[0],
        }
    }

    pub(super) fn can_bind_storage(&self) -> bool {
        let view = self.view();
        view.storage.usage == TextureUsage::SampledStorage && view.range.levels == 1
    }
    pub(super) fn descriptor(&self) -> DescriptorImageInfo {
        let view = self.view();
        DescriptorImageInfo {
            sampler: view.sampling.sampler,
            view: view.sampling.view,
            layout: view.storage.usage.shader_layout(),
        }
    }
    fn view(&self) -> &Rc<ImageView> {
        match self {
            Self::D2(texture) => &texture.1,
            Self::D3(texture) => &texture.1,
        }
    }
    pub(super) fn overlaps_mips(&self, other: &Self) -> bool {
        let first = self.view();
        let second = other.view();
        Rc::ptr_eq(&first.storage, &second.storage)
            && first.range.base_mip < second.range.base_mip + second.range.levels
            && second.range.base_mip < first.range.base_mip + first.range.levels
    }
    pub(super) fn sampling_view(&self) -> Rc<ImageView> {
        self.view().clone()
    }
}
#[allow(dead_code)] // Produced by the B range check.
#[repr(u32)]
enum ImageRowsStatus { Valid, RowStride, Range }

#[repr(C)]
struct ImagePageSource {
    first: u64,
    width: u32,
    height: u32,
    row_stride: u32,
    count: u32,
    page_records: u32,
    texel_bytes: u32,
}

#[repr(C)]
struct ImagePageRegion {
    byte_offset: u64,
    page: u32,
    first_in_page: u32,
    row_length: u32,
    column: u32,
    row: u32,
    width: u32,
    height: u32,
}

unsafe extern "C-unwind" {
    #[link_name = "codec.type_layout::image_rows_status"]
    fn image_rows_status(first: u64, width: u32, height: u32, row_stride: u32, count: u32) -> ImageRowsStatus;

    #[link_name = "codec.type_layout::image_page_regions"]
    fn image_page_regions(source: ImagePageSource, context: *mut c_void,
        record: unsafe extern "C-unwind" fn(*mut c_void, ImagePageRegion));
}

impl Commands {
    pub(super) fn copy_dataset_to_image(
        &self, source: &GpuDataset, image: u64, mip: u32, size: [u32; 2],
        first_pixel: u64, row_stride: u32, source_pages: &mut Vec<Rc<Allocation>>,
    ) {
        struct Recording<'a> {
            commands: &'a Commands,
            pages: &'a [Rc<Allocation>],
            retained_pages: &'a mut Vec<Rc<Allocation>>,
            image: u64,
            mip: u32,
        }
        unsafe extern "C-unwind" fn record(context: *mut c_void, region: ImagePageRegion) {
            let recording = unsafe { &mut *context.cast::<Recording<'_>>() };
            let buffer = &recording.pages[region.page as usize];
            if region.first_in_page != 0 && !recording.retained_pages.iter().any(|page| Rc::ptr_eq(page, buffer)) {
                recording.retained_pages.push(buffer.clone());
            }
            let copy = BufferImageCopy {
                offset: region.byte_offset,
                row_length: region.row_length,
                image_height: 0,
                subresource: Subresource { aspect: 1, mip: recording.mip, base_layer: 0, layers: 1 },
                image_offset: [region.column as i32, region.row as i32, 0],
                extent: VkExtent3D { width: region.width, height: region.height, depth: 1 },
            };
            let commands = recording.commands;
            unsafe {
                (commands.inner.functions.vkCmdCopyBufferToImage)(
                    commands.raw(), buffer.buffer, recording.image, 7, 1, &copy,
                );
            }
        }
        let mut recording = Recording { commands: self, pages: &source.pages,
            retained_pages: source_pages, image, mip };
        let regions = ImagePageSource {
            first: first_pixel, width: size[0], height: size[1], row_stride,
            count: source.count, page_records: source.page_records(), texel_bytes: source.stride,
        };
        unsafe { image_page_regions(regions, std::ptr::from_mut(&mut recording).cast(), record) };
    }
}
impl Device {
    pub fn upload_texture(&self, source: &crate::Texture2D) -> Result<Texture> {
        self.upload_texture_with_usage(source, TextureUsage::Sampled)
    }
    /// 上传二维纹理并按实际用途创建原图像。
    pub fn upload_texture_with_usage(&self, source: &crate::Texture2D, usage: TextureUsage) -> Result<Texture> {
        let [width, height] = source.dimensions();
        let [u, v] = source.address();
        self.upload_image([width, height, 1], [u, v, crate::TextureAddress::Clamp], source.format(), usage,
            source.levels.iter().map(|m| &m.pixels))
    }
    pub fn upload_texture3d(&self, source: &crate::Texture3D) -> Result<Texture<3>> {
        self.upload_image(source.dimensions(), source.address(), source.format(), TextureUsage::Sampled,
            source.levels.iter().map(|m| &m.pixels))
    }
    /// 从同设备原GPU记录直接复制已有mip；记录stride就是format的真实texel字节数。
    /// 只在提交成功后更新源last_use，返回时不等待设备复制。
    pub fn copy_texture(&self, sources: &mut [GpuDataset], dimensions: [u32; 2],
        format: crate::TextureFormat, address: [crate::TextureAddress; 2],
        levels: &[TextureCopyLevel]) -> Result<Texture> {
        self.copy_texture_with_usage(sources, dimensions, format, address, levels, TextureUsage::Sampled)
    }
    /// 从同设备记录复制二维 mip，并按实际用途创建原图像。
    pub fn copy_texture_with_usage(&self, sources: &mut [GpuDataset], dimensions: [u32; 2],
        format: crate::TextureFormat, address: [crate::TextureAddress; 2],
        levels: &[TextureCopyLevel], usage: TextureUsage) -> Result<Texture> {
        let base = [dimensions[0], dimensions[1], 1];
        if dimensions.contains(&0) || levels.is_empty() || levels.len() > mip_level_count(base) {
            return Err(error("纹理尺寸和mip链必须是非空的合法二维链"));
        }
        // Each selected slot has its own last-use point, even when two slots borrow the same storage.
        let mut used_sources = Vec::new();
        for (mip, level) in levels.iter().enumerate() {
            let [width, height, _] = mip_extent(base, mip as u32);
            let source = sources.get(level.source).ok_or_else(|| error("纹理mip的GPU源下标越界"))?;
            if !used_sources.contains(&level.source) {
                if !Rc::ptr_eq(&source.allocation.inner, &self.inner) {
                    return Err(error("纹理GPU源属于另一设备"));
                }
                if source.stride != format.texel_bytes() as u32 {
                    return Err(error("纹理GPU源记录stride必须等于实际texel字节数"));
                }
                used_sources.push(level.source);
            }
            match unsafe { image_rows_status(level.offset, width, height, level.row_stride, source.count) } {
                ImageRowsStatus::Valid => {}
                ImageRowsStatus::RowStride => return Err(error("纹理GPU源行步长小于本级宽度")),
                ImageRowsStatus::Range => return Err(error("纹理mip超过原GPU源记录范围")),
            }
        }
        let mut source_stage = 0;
        let mut source_access = 0;
        let mut dependencies = DependencySources::default();
        for &index in &used_sources {
            let source = &sources[index];
            source_stage |= source.producer.stage();
            source_access |= source.producer.access();
            if let Some(previous) = source.dependency() {
                dependencies.insert(previous);
            }
        }
        let dependencies = dependencies.prepare()?;
        let texture = self.create_image::<2>(base,
            [address[0], address[1], crate::TextureAddress::Clamp], format, levels.len() as u32, usage)?;
        let texture = self.write_image(texture, None, dependencies, |commands, texture, source_pages| {
            commands.barrier(source_stage, 0x1000, source_access, 0x800);
            for (mip, level) in levels.iter().enumerate() {
                let [width, height, _] = mip_extent(base, mip as u32);
                commands.copy_dataset_to_image(
                    &sources[level.source], texture.image, mip as u32, [width, height],
                    level.offset, level.row_stride, source_pages,
                );
            }
            // 原producer仍表示最后写；本次真实Transfer读必须先于后继源写。
            commands.barrier(0x1000, 0x1800, 0x800, 0x1040);
        })?;
        for index in used_sources {
            sources[index].used_by_image_copy(texture.produced().clone());
        }
        Ok(texture)
    }
    fn upload_image<'a, const D: usize>(&self, dimensions: [u32; 3], address: [crate::TextureAddress; 3],
        format: crate::TextureFormat, usage: TextureUsage,
        levels: impl ExactSizeIterator<Item = &'a crate::TextureTexels>) -> Result<Texture<D>> {
        let texture = self.create_image::<D>(dimensions, address, format, levels.len() as u32, usage)?;
        let (copies, bytes) = mip_copies(dimensions, texture.view.range, format.texel_bytes() as u64);
        let staging = Allocation::new(self.inner.clone(), bytes, 1, 6, 1)?;
        let mapped = staging.mapping()?;
        for (pixels, (copy, &count)) in levels.zip(copies.regions.iter().zip(&copies.payloads)) {
            unsafe {
                std::ptr::copy_nonoverlapping(
                    pixels.as_bytes().as_ptr(), mapped.cast::<u8>().add(copy.offset as usize),
                    count,
                );
            }
        }
        let buffer = staging.buffer;
        self.write_image(texture, Some(staging), Dependencies::default(), |commands, texture, _| {
            unsafe {
                (self.inner.functions.vkCmdCopyBufferToImage)(
                    commands.raw(), buffer, texture.image, 7, copies.regions.len() as u32, copies.regions.as_ptr(),
                );
            }
        })
    }
    fn create_image<const D: usize>(&self, dimensions: [u32; 3], address: [crate::TextureAddress; 3],
        format: crate::TextureFormat, mips: u32, usage: TextureUsage) -> Result<SampledImage> {
        let inner = &self.inner;
        let instance = &inner.owner._instance;
        let functions = &inner.functions;
        let driver = unsafe {
            ImageDriver {
                format_properties: instance.library.get(instance.instance, c"vkGetPhysicalDeviceFormatProperties")?,
                image_properties: instance.library.get(instance.instance, c"vkGetPhysicalDeviceImageFormatProperties")?,
                create_image: functions.vkCreateImage,
                memory_requirements: functions.vkGetImageMemoryRequirements,
                allocate: functions.vkAllocateMemory,
                bind: functions.vkBindImageMemory,
                create_view: functions.vkCreateImageView,
                create_sampler: functions.vkCreateSampler,
                image_release: ImageRelease { destroy: functions.vkDestroyImage, free: functions.vkFreeMemory },
                sampling_release: SamplingRelease { destroy_view: functions.vkDestroyImageView,
                    destroy_sampler: functions.vkDestroySampler },
            }
        };
        let [width,height,depth] = dimensions;
        let repeat_axes = address.into_iter().enumerate().fold(0, |mask,(axis,mode)| {
            mask | (u32::from(mode == crate::TextureAddress::Repeat) << axis)
        });
        let request = ImageRequest {
            extent: VkExtent3D { width,height,depth },
            dimensions: D as u32,
            format: format as u32,
            mips,
            repeat_axes,
            usage,
        };
        let memory = ImageMemoryTypes { records: inner.memory.memoryTypes.as_ptr(),
            count: inner.memory.memoryTypeCount };
        let started = unsafe { create_image(inner.physical, inner.owner.device,
            inner.samplers.borrow_mut().as_mut_ptr(), request, memory, driver) };
        match started.failure {
            0 => (),
            1 => {
                let operations = match usage {
                    TextureUsage::Sampled => "线性过滤与双向传输",
                    TextureUsage::SampledStorage => "线性过滤、双向传输与存储",
                };
                return Err(error(format!("设备不支持{format:?} sampled image的{operations}")));
            }
            2 => check(started.status, "vkGetPhysicalDeviceImageFormatProperties")?,
            3 => return Err(error(format!("纹理尺寸、mip或采样数超出设备 image{D}D 格式能力"))),
            4 => check(started.status, "vkCreateImage")?,
            5 => return Err(error("纹理缺少 device-local 内存类型")),
            6 => check(started.status, "vkAllocateMemory(image)")?,
            7 => check(started.status, "vkBindImageMemory")?,
            8 => check(started.status, "vkCreateImageView")?,
            9 => check(started.status, "vkCreateSampler")?,
            _ => unreachable!(),
        }
        let storage = Rc::new(Storage {
            inner: inner.clone(),
            image: started.storage.image,
            memory: started.storage.memory,
            allocated_bytes: started.storage.bytes,
            usage,
        });
        let view = Rc::new(ImageView { storage, sampling: started.sampling,
            range: SubresourceRange::color(0, mips) });
        Ok(SampledImage { view, dimensions, format })
    }
    fn write_image<const D: usize>(&self, sampled: SampledImage, staging: Option<Allocation>,
        dependencies: Dependencies, record: impl FnOnce(&Commands, &Storage, &mut Vec<Rc<Allocation>>)) -> Result<Texture<D>> {
        let f = &self.inner.functions;
        let commands = Commands::new(self.inner.clone())?;
        let texture = &sampled.view.storage;
        let range = sampled.view.range;
        unsafe {
            let barrier = ImageBarrier {
                kind: 45,
                next: null(),
                source_access: 0,
                target_access: 0x1000,
                old_layout: 0,
                new_layout: 7,
                source_family: u32::MAX,
                target_family: u32::MAX,
                image: texture.image,
                range,
            };
            (f.vkCmdPipelineBarrier)(
                commands.raw(),
                1,
                0x1000,
                0,
                0,
                null(),
                0,
                null(),
                1,
                (&barrier as *const ImageBarrier).cast(),
            );
        }
        let mut source_pages = Vec::new();
        record(&commands, texture, &mut source_pages);
        unsafe {
            let barrier = ImageBarrier {
                kind: 45,
                next: null(),
                source_access: 0x1000,
                target_access: texture.usage.shader_access(),
                old_layout: 7,
                new_layout: texture.usage.shader_layout(),
                source_family: u32::MAX,
                target_family: u32::MAX,
                image: texture.image,
                range,
            };
            (f.vkCmdPipelineBarrier)(
                commands.raw(),
                0x1000,
                0x800,
                0,
                0,
                null(),
                0,
                null(),
                1,
                (&barrier as *const ImageBarrier).cast(),
            );
        }
        let produced = Execution::submit(
            ExecutionResources::ImageCopy {
                commands,
                _staging: staging,
                _source_pages: source_pages,
                _storage: texture.clone(),
            },
            dependencies,
        )?;
        Ok(Texture(Rc::new(Image { dimensions: sampled.dimensions, format: sampled.format, produced }), sampled.view, None))
    }
    /// 同步读回该纹理视图的 mip，返回独立 CPU 存储并恢复图像访问布局。
    pub fn download_texture(&self, source: &Texture) -> Result<crate::Texture2D> {
        let levels = self.download_image(source, |[width, height, _], pixels| crate::TextureMip { width, height, pixels })?;
        Ok(crate::Texture2D { levels: levels.into(), address: source.address() })
    }
    /// 显式同步读回同一原生三维图像的全部体mip，恢复原采样布局。
    pub fn download_texture3d(&self, source: &Texture<3>) -> Result<crate::Texture3D> {
        let levels = self.download_image(source, |[width, height, depth], pixels| crate::TextureMip3D { width, height, depth, pixels })?;
        Ok(crate::Texture3D { levels: levels.into(), address: source.address() })
    }
    fn download_image<const D: usize, M>(&self, source: &Texture<D>,
        mut mip: impl FnMut([u32; 3], crate::TextureTexels) -> M) -> Result<Vec<M>> {
        if !source.belongs_to(&self.inner) {
            return Err(error("纹理属于另一设备"));
        }
        self.inner.active_sequence()?;
        let previous = Execution::borrow_synchronous(Some(source.produced()))?;
        let view = &source.1;
        let texture = &view.storage;
        let format = source.format();
        let (copies, bytes) = mip_copies(source.extent(), view.range, format.texel_bytes() as u64);
        let target = Allocation::new(self.inner.clone(), bytes, 2, 6, 1)?;
        let commands = Commands::new(self.inner.clone())?;
        unsafe {
            // 等待本队列此前的图像访问，复制后恢复原图像布局。
            let barrier = ImageBarrier {
                kind: 45,
                next: null(),
                source_access: 0x18000,
                target_access: 0x800,
                old_layout: texture.usage.shader_layout(),
                new_layout: 6,
                source_family: u32::MAX,
                target_family: u32::MAX,
                image: texture.image,
                range: view.range,
            };
            (self.inner.functions.vkCmdPipelineBarrier)(
                commands.raw(),
                0x10000,
                0x1000,
                0,
                0,
                null(),
                0,
                null(),
                1,
                (&barrier as *const ImageBarrier).cast(),
            );
            (self.inner.functions.vkCmdCopyImageToBuffer)(
                commands.raw(),
                texture.image,
                6,
                target.buffer,
                copies.regions.len() as u32,
                copies.regions.as_ptr(),
            );
            let barrier = ImageBarrier {
                source_access: 0x800,
                target_access: texture.usage.shader_access(),
                old_layout: 6,
                new_layout: texture.usage.shader_layout(),
                ..barrier
            };
            (self.inner.functions.vkCmdPipelineBarrier)(
                commands.raw(),
                0x1000,
                0x800,
                0,
                0,
                null(),
                0,
                null(),
                1,
                (&barrier as *const ImageBarrier).cast(),
            );
        }
        commands.barrier(0x1000, 0x4000, 0x1000, 0x2000);
        let point = commands.submit_with(&[], &[], &[])?;
        let result = Execution::wait_synchronous(&point, previous);
        drop(commands);
        drop(point);
        result?;
        let mut levels = Vec::with_capacity(copies.regions.len());
        target.read_with(|mapped| -> Result<()> {
            for (copy, &count) in copies.regions.iter().zip(&copies.payloads) {
                let width = copy.extent.width;
                let height = copy.extent.height;
                let depth = copy.extent.depth;
                let bytes =
                    unsafe { std::slice::from_raw_parts(mapped.add(copy.offset as usize), count) };
                let pixels = crate::TextureTexels::from_bytes(format, bytes)?;
                levels.push(mip([width, height, depth], pixels));
            }
            Ok(())
        })??;
        Ok(levels)
    }
}
impl Drop for Storage {
    fn drop(&mut self) {
        let functions = &self.inner.functions;
        let storage = ImageStorage { image: self.image, memory: self.memory, bytes: self.allocated_bytes };
        let release = ImageRelease { destroy: functions.vkDestroyImage, free: functions.vkFreeMemory };
        unsafe { release_image_storage(self.inner.owner.device, storage, release) };
    }
}
