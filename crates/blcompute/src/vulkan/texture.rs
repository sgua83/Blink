//! 不可变 sampled image；实际命令持有纹理直到原生完成。
use super::*;
use crate::texture::{mip_extent, mip_level_count};
#[repr(C)]
pub(super) struct IndexingFeatures {
    pub(super) kind: u32,
    pub(super) next: *mut c_void,
    pub(super) capabilities: [u32; 20],
}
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
    regions: Vec<BufferImageCopy>,
    payloads: Vec<usize>,
}

unsafe extern "C-unwind" fn record_mip_copy(context: *mut c_void, mip: u32, plan: StagedImageMip) {
    let copies = unsafe { &mut *context.cast::<MipCopies>() };
    copies.regions.push(BufferImageCopy {
        offset: plan.offset,
        row_length: 0,
        image_height: 0,
        subresource: Subresource { aspect: 1, mip, base_layer: 0, layers: 1 },
        image_offset: [0; 3],
        extent: plan.extent,
    });
    copies.payloads.push(plan.bytes as usize);
}

fn mip_copies(dimensions: [u32; 3], levels: u32, texel_bytes: u64) -> (MipCopies, u64) {
    let mut copies = MipCopies {
        regions: Vec::with_capacity(levels as usize),
        payloads: Vec::with_capacity(levels as usize),
    };
    let [width, height, depth] = dimensions;
    let bytes = unsafe {
        staged_image_mips(VkExtent3D { width, height, depth }, levels, texel_bytes, 4,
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
    fn color(levels: u32) -> Self {
        Self { aspect: 1, base_mip: 0, levels, base_layer: 0, layers: 1 }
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

#[repr(C)]
pub(super) struct ImageCreateInfo {
    kind: u32,
    next: *const c_void,
    flags: u32,
    image_type: u32,
    format: u32,
    extent: VkExtent3D,
    mips: u32,
    layers: u32,
    samples: u32,
    tiling: u32,
    usage: u32,
    sharing: u32,
    family_count: u32,
    families: *const u32,
    initial_layout: u32,
}
#[repr(C)]
pub(super) struct ImageViewCreateInfo {
    kind: u32,
    next: *const c_void,
    flags: u32,
    image: u64,
    view_type: u32,
    format: u32,
    components: [u32; 4],
    range: SubresourceRange,
}
#[repr(C)]
pub(super) struct SamplerCreateInfo {
    kind: u32,
    next: *const c_void,
    flags: u32,
    mag_filter: u32,
    min_filter: u32,
    mipmap_mode: u32,
    address_u: u32,
    address_v: u32,
    address_w: u32,
    mip_bias: f32,
    anisotropy: u32,
    max_anisotropy: f32,
    compare: u32,
    compare_op: u32,
    min_lod: f32,
    max_lod: f32,
    border: u32,
    unnormalized: u32,
}
#[repr(C)]
struct FormatProperties {
    linear: u32,
    optimal: u32,
    buffer: u32,
}
#[repr(C)]
struct ImageFormatProperties {
    extent: VkExtent3D,
    mips: u32,
    layers: u32,
    samples: u32,
    resource_bytes: u64,
}
#[repr(C)]
pub(super) struct DescriptorImageInfo {
    sampler: u64,
    view: u64,
    layout: u32,
}
pub(super) struct Sampler {
    inner: Rc<Inner>,
    handle: u64,
    address: [crate::TextureAddress; 3],
}
impl Sampler {
    fn slot(address: [crate::TextureAddress; 3]) -> usize {
        address.into_iter().enumerate().fold(0, |slot, (axis, mode)|
            slot | (usize::from(mode == crate::TextureAddress::Repeat) << axis))
    }
}
impl Inner {
    fn sampler(self: &Rc<Self>, address: [crate::TextureAddress; 3]) -> Result<Rc<Sampler>> {
        let mut samplers = self.samplers.borrow_mut();
        let slot = &mut samplers[Sampler::slot(address)];
        if let Some(sampler) = slot.upgrade() {
            return Ok(sampler);
        }
        let mode = |axis: usize| match address[axis] {
            crate::TextureAddress::Clamp => 2,
            crate::TextureAddress::Repeat => 0,
        };
        let info = SamplerCreateInfo {
            kind: 31,
            next: null(),
            flags: 0,
            mag_filter: 1,
            min_filter: 1,
            mipmap_mode: 1,
            address_u: mode(0),
            address_v: mode(1),
            address_w: mode(2),
            mip_bias: 0.0,
            anisotropy: 0,
            max_anisotropy: 1.0,
            compare: 0,
            compare_op: 7,
            min_lod: 0.0,
            // VK_LOD_CLAMP_NONE. The image view supplies the actual mip range.
            max_lod: 1000.0,
            border: 0,
            unnormalized: 0,
        };
        let mut handle = 0;
        check(
            unsafe { (self.functions.vkCreateSampler)(self.owner.device, &info, null(), &mut handle) },
            "vkCreateSampler",
        )?;
        let sampler = Rc::new(Sampler { inner: self.clone(), handle, address });
        *slot = Rc::downgrade(&sampler);
        Ok(sampler)
    }
}
impl Drop for Sampler {
    fn drop(&mut self) {
        self.inner.samplers.borrow_mut()[Self::slot(self.address)] = std::rc::Weak::new();
        unsafe { (self.inner.functions.vkDestroySampler)(self.inner.owner.device, self.handle, null()) };
    }
}
pub(super) struct Storage {
    inner: Rc<Inner>,
    image: u64,
    memory: u64,
    allocated_bytes: u64,
}
struct ImageView {
    inner: Rc<Inner>,
    handle: u64,
}
impl Drop for ImageView {
    fn drop(&mut self) {
        unsafe { (self.inner.functions.vkDestroyImageView)(self.inner.owner.device, self.handle, null()) };
    }
}
struct SampledImage {
    view: ImageView,
    sampler: Rc<Sampler>,
    storage: Storage,
    dimensions: [u32; 3],
    mips: u32,
    format: crate::TextureFormat,
}
// 采样视图与采样器在最后一个采样持有者退出时释放。原复制只接收图像分配。
struct Image {
    sampled: ManuallyDrop<SampledImage>,
    produced: Rc<Execution>,
}
impl Drop for Image {
    fn drop(&mut self) {
        let SampledImage { view, sampler, storage, .. } =
            unsafe { ManuallyDrop::take(&mut self.sampled) };
        drop(view);
        drop(sampler);
        self.produced.discard_image(storage);
    }
}
/// 一个既有二维mip在原GPU数据集中的记录布局；每条记录是一份已编码texel。
#[derive(Clone, Copy, Debug)]
pub struct TextureCopyLevel {
    pub source: usize,
    pub offset: u64,
    pub row_stride: u32,
}
#[derive(Clone)]
pub struct Texture<const D: usize = 2>(Rc<Image>);
impl<const D: usize> Texture<D> {
    pub fn format(&self) -> crate::TextureFormat {
        self.0.sampled.format
    }
    pub fn address(&self) -> [crate::TextureAddress; D] {
        std::array::from_fn(|i| self.0.sampled.sampler.address[i])
    }
    pub fn dimensions(&self) -> [u32; D] {
        std::array::from_fn(|i| self.0.sampled.dimensions[i])
    }
    pub fn mip_count(&self) -> u32 {
        self.0.sampled.mips
    }
    pub fn allocated_bytes(&self) -> u64 {
        self.0.sampled.storage.allocated_bytes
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
        Rc::ptr_eq(&self.0.sampled.storage.inner, inner)
    }
    pub(super) fn descriptor(&self) -> DescriptorImageInfo {
        DescriptorImageInfo {
            sampler: self.0.sampled.sampler.handle,
            view: self.0.sampled.view.handle,
            layout: 5,
        }
    }
}
/// 提交输入保留原图像所有者；不同维度不会改变同一图像的身份。
#[derive(Clone)]
pub enum TextureInput { D2(Texture), D3(Texture<3>) }
impl From<Texture> for TextureInput { fn from(value: Texture) -> Self { Self::D2(value) } }
impl From<Texture<3>> for TextureInput { fn from(value: Texture<3>) -> Self { Self::D3(value) } }
impl TextureInput {
    pub(super) fn format(&self) -> crate::TextureFormat {
        match self { Self::D2(t) => t.format(), Self::D3(t) => t.format() }
    }
    pub fn dimension(&self) -> blanguage::ast::TextureDimension {
        match self { Self::D2(_) => blanguage::ast::TextureDimension::D2, Self::D3(_) => blanguage::ast::TextureDimension::D3 }
    }
    pub(super) fn produced(&self) -> &Rc<Execution> {
        match self { Self::D2(t) => t.produced(), Self::D3(t) => t.produced() }
    }
    pub(super) fn belongs_to(&self, inner: &Rc<Inner>) -> bool {
        match self { Self::D2(t) => t.belongs_to(inner), Self::D3(t) => t.belongs_to(inner) }
    }
    pub(super) fn descriptor(&self) -> DescriptorImageInfo {
        match self { Self::D2(t) => t.descriptor(), Self::D3(t) => t.descriptor() }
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
                    commands.command, buffer.buffer, recording.image, 7, 1, &copy,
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
        let [width, height] = source.dimensions();
        let [u, v] = source.address();
        self.upload_image([width, height, 1], [u, v, crate::TextureAddress::Clamp], source.format(),
            source.levels.iter().map(|m| &m.pixels))
    }
    pub fn upload_texture3d(&self, source: &crate::Texture3D) -> Result<Texture<3>> {
        self.upload_image(source.dimensions(), source.address(), source.format(),
            source.levels.iter().map(|m| &m.pixels))
    }
    /// 从同设备原GPU记录直接复制已有mip；记录stride就是format的真实texel字节数。
    /// 只在提交成功后更新源last_use，返回时不等待设备复制。
    pub fn copy_texture(&self, sources: &mut [GpuDataset], dimensions: [u32; 2],
        format: crate::TextureFormat, address: [crate::TextureAddress; 2],
        levels: &[TextureCopyLevel]) -> Result<Texture> {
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
            [address[0], address[1], crate::TextureAddress::Clamp], format, levels.len() as u32)?;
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
        format: crate::TextureFormat, levels: impl ExactSizeIterator<Item = &'a crate::TextureTexels>) -> Result<Texture<D>> {
        let texture = self.create_image::<D>(dimensions, address, format, levels.len() as u32)?;
        let (copies, bytes) = mip_copies(dimensions, texture.mips, format.texel_bytes() as u64);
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
                    commands.command, buffer, texture.image, 7, copies.regions.len() as u32, copies.regions.as_ptr(),
                );
            }
        })
    }
    fn create_image<const D: usize>(&self, dimensions: [u32; 3], address: [crate::TextureAddress; 3],
        format: crate::TextureFormat, mips: u32) -> Result<SampledImage> {
        let inner = &self.inner;
        let native_format = match format {
            crate::TextureFormat::Rgba32Float => 109,
            crate::TextureFormat::Rgba8Unorm => 37,
            crate::TextureFormat::Rgba8Srgb => 43,
            crate::TextureFormat::R8Unorm => 9,
            crate::TextureFormat::Rg16Unorm => 77,
            crate::TextureFormat::Rgb10A2Unorm => 64,
            crate::TextureFormat::R11G11B10Float => 122,
            crate::TextureFormat::R16Float => 76,
        };
        unsafe {
            let instance = &inner.owner._instance;
            let properties: unsafe extern "system" fn(
                VkPhysicalDevice,
                u32,
                *mut FormatProperties,
            ) = instance
                .library
                .get(instance.instance, c"vkGetPhysicalDeviceFormatProperties")?;
            let mut support: FormatProperties = zero();
            properties(inner.physical, native_format, &mut support);
            if support.optimal & 0xd001 != 0xd001 {
                return Err(error(format!(
                    "设备不支持{format:?} sampled image的线性过滤与双向传输"
                )));
            }
            let image_properties: unsafe extern "system" fn(
                VkPhysicalDevice, u32, u32, u32, u32, u32, *mut ImageFormatProperties,
            ) -> i32 = instance.library.get(instance.instance, c"vkGetPhysicalDeviceImageFormatProperties")?;
            let mut support: ImageFormatProperties = zero();
            check(image_properties(inner.physical, native_format, D as u32 - 1, 0, 7, 0, &mut support),
                "vkGetPhysicalDeviceImageFormatProperties")?;
            let maximum = [support.extent.width, support.extent.height, support.extent.depth];
            if dimensions.iter().zip(maximum).any(|(n, max)| *n > max)
                || mips > support.mips || support.samples & 1 == 0
            {
                return Err(error(format!("纹理尺寸、mip或采样数超出设备 image{D}D 格式能力")));
            }
            let mut texture = Storage {
                inner: inner.clone(),
                image: 0,
                memory: 0,
                allocated_bytes: 0,
            };
            let f = &inner.functions;
            let device = inner.owner.device;
            let mut ci: ImageCreateInfo = zero();
            ci.kind = 14;
            ci.image_type = D as u32 - 1;
            ci.format = native_format;
            ci.extent = VkExtent3D {
                width: dimensions[0],
                height: dimensions[1],
                depth: dimensions[2],
            };
            ci.mips = mips;
            ci.layers = 1;
            ci.samples = 1;
            ci.usage = 7;
            check(
                (f.vkCreateImage)(device, &ci, null(), &mut texture.image),
                "vkCreateImage",
            )?;
            let mut required: VkMemoryRequirements = zero();
            (f.vkGetImageMemoryRequirements)(device, texture.image, &mut required);
            texture.allocated_bytes = required.size;
            let index = (0..inner.memory.memoryTypeCount)
                .find(|i| {
                    required.memoryTypeBits & (1 << i) != 0
                        && inner.memory.memoryTypes[*i as usize].propertyFlags & 1 != 0
                })
                .ok_or_else(|| error("纹理缺少 device-local 内存类型"))?;
            let ai = VkMemoryAllocateInfo {
                sType: 5,
                pNext: null(),
                allocationSize: required.size,
                memoryTypeIndex: index,
            };
            check(
                (f.vkAllocateMemory)(device, &ai, null(), &mut texture.memory),
                "vkAllocateMemory(image)",
            )?;
            check(
                (f.vkBindImageMemory)(device, texture.image, texture.memory, 0),
                "vkBindImageMemory",
            )?;
            let vi = ImageViewCreateInfo {
                kind: 15,
                next: null(),
                flags: 0,
                image: texture.image,
                view_type: D as u32 - 1,
                format: native_format,
                components: [0; 4],
                range: SubresourceRange::color(mips),
            };
            let mut handle = 0;
            check(
                (f.vkCreateImageView)(device, &vi, null(), &mut handle),
                "vkCreateImageView",
            )?;
            let view = ImageView { inner: inner.clone(), handle };
            let sampler = inner.sampler(address)?;
            Ok(SampledImage { view, sampler, storage: texture, dimensions, mips, format })
        }
    }
    fn write_image<const D: usize>(&self, sampled: SampledImage, staging: Option<Allocation>,
        dependencies: Dependencies, record: impl FnOnce(&Commands, &Storage, &mut Vec<Rc<Allocation>>)) -> Result<Texture<D>> {
        let f = &self.inner.functions;
        let commands = Commands::new(self.inner.clone())?;
        let texture = &sampled.storage;
        let range = SubresourceRange::color(sampled.mips);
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
                commands.command,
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
                target_access: 0x20,
                old_layout: 7,
                new_layout: 5,
                source_family: u32::MAX,
                target_family: u32::MAX,
                image: texture.image,
                range,
            };
            (f.vkCmdPipelineBarrier)(
                commands.command,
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
            ExecutionResources::ImageCopy { commands, _staging: staging, _source_pages: source_pages, discarded: None },
            dependencies,
        )?;
        Ok(Texture(Rc::new(Image { sampled: ManuallyDrop::new(sampled), produced })))
    }
    /// 显式同步读回真实图像的全部 mip；返回独立 CPU 存储并恢复采样布局。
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
        let sampled = &source.0.sampled;
        let texture = &sampled.storage;
        let (copies, bytes) = mip_copies(
            sampled.dimensions,
            sampled.mips,
            sampled.format.texel_bytes() as u64,
        );
        let target = Allocation::new(self.inner.clone(), bytes, 2, 6, 1)?;
        let commands = Commands::new(self.inner.clone())?;
        unsafe {
            // 布局转换覆盖本队列此前的上传与采样，复制后恢复采样布局。
            let barrier = ImageBarrier {
                kind: 45,
                next: null(),
                source_access: 0x18000,
                target_access: 0x800,
                old_layout: 5,
                new_layout: 6,
                source_family: u32::MAX,
                target_family: u32::MAX,
                image: texture.image,
                range: SubresourceRange::color(sampled.mips),
            };
            (self.inner.functions.vkCmdPipelineBarrier)(
                commands.command,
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
                commands.command,
                texture.image,
                6,
                target.buffer,
                copies.regions.len() as u32,
                copies.regions.as_ptr(),
            );
            let barrier = ImageBarrier {
                source_access: 0x800,
                target_access: 0x20,
                old_layout: 6,
                new_layout: 5,
                ..barrier
            };
            (self.inner.functions.vkCmdPipelineBarrier)(
                commands.command,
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
                let pixels = crate::TextureTexels::from_bytes(sampled.format, bytes)?;
                levels.push(mip([width, height, depth], pixels));
            }
            Ok(())
        })??;
        Ok(levels)
    }
}
impl Drop for Storage {
    fn drop(&mut self) {
        unsafe {
            let f = &self.inner.functions;
            let device = self.inner.owner.device;
            if self.image != 0 {
                (f.vkDestroyImage)(device, self.image, null());
            }
            if self.memory != 0 {
                (f.vkFreeMemory)(device, self.memory, null());
            }
        }
    }
}
