//! 不可变有类型纹理与独立资产；CPU描述只借用实际texel存储，不生成解码镜像。
use crate::{Result, error};
use std::{
    ffi::c_void,
    fs::File,
    io::{ErrorKind, Read},
    path::Path,
    sync::Arc,
};
pub use blanguage::ast::TextureFormat;
pub enum TextureTexels {
    Rgba32Float(Vec<[f32; 4]>),
    Rgba8Unorm(Vec<[u8; 4]>),
    Rgba8Srgb(Vec<[u8; 4]>),
    R8Unorm(Vec<u8>),
    Rg16Unorm(Vec<[u16; 2]>),
    Rgb10A2Unorm(Vec<u32>),
    R11G11B10Float(Vec<u32>),
    R16Float(Vec<u16>),
}
impl From<Vec<[f32; 4]>> for TextureTexels {
    fn from(value: Vec<[f32; 4]>) -> Self {
        Self::Rgba32Float(value)
    }
}
impl TextureTexels {
    pub fn format(&self) -> TextureFormat {
        match self {
            Self::Rgba32Float(_) => TextureFormat::Rgba32Float,
            Self::Rgba8Unorm(_) => TextureFormat::Rgba8Unorm,
            Self::Rgba8Srgb(_) => TextureFormat::Rgba8Srgb,
            Self::R8Unorm(_) => TextureFormat::R8Unorm,
            Self::Rg16Unorm(_) => TextureFormat::Rg16Unorm,
            Self::Rgb10A2Unorm(_) => TextureFormat::Rgb10A2Unorm,
            Self::R11G11B10Float(_) => TextureFormat::R11G11B10Float,
            Self::R16Float(_) => TextureFormat::R16Float,
        }
    }
    pub fn as_bytes(&self) -> &[u8] {
        let (pixels, bytes): (*const u8, usize) = match self {
            Self::Rgba32Float(v) => (v.as_ptr().cast(), v.len() * 16),
            Self::Rgba8Unorm(v) | Self::Rgba8Srgb(v) => (v.as_ptr().cast(), v.len() * 4),
            Self::R8Unorm(v) => (v.as_ptr(), v.len()),
            Self::R16Float(v) => (v.as_ptr().cast(), v.len() * 2),
            Self::Rg16Unorm(v) => (v.as_ptr().cast(), v.len() * 4),
            Self::Rgb10A2Unorm(v) | Self::R11G11B10Float(v) => (v.as_ptr().cast(), v.len() * 4),
        };
        unsafe { std::slice::from_raw_parts(pixels, bytes) }
    }
    pub fn from_bytes(format: TextureFormat, bytes: &[u8]) -> Result<Self> {
        if !bytes.len().is_multiple_of(format.texel_bytes()) {
            return Err(error("texel负载不满足格式字节布局"));
        }
        // 调用类型均为每种bit模式有效的数值数组；保留NaN载荷与所有原始位。
        fn copy<T: Copy>(bytes: &[u8]) -> Vec<T> {
            let count = bytes.len() / std::mem::size_of::<T>();
            let mut data = Vec::<T>::with_capacity(count);
            unsafe {
                std::ptr::copy_nonoverlapping(
                    bytes.as_ptr(),
                    data.as_mut_ptr().cast(),
                    bytes.len(),
                );
                data.set_len(count);
            }
            data
        }
        Ok(match format {
            TextureFormat::Rgba32Float => Self::Rgba32Float(copy(bytes)),
            TextureFormat::Rgba8Unorm => Self::Rgba8Unorm(copy(bytes)),
            TextureFormat::Rgba8Srgb => Self::Rgba8Srgb(copy(bytes)),
            TextureFormat::R8Unorm => Self::R8Unorm(bytes.to_vec()),
            TextureFormat::Rg16Unorm => Self::Rg16Unorm(copy(bytes)),
            TextureFormat::Rgb10A2Unorm => Self::Rgb10A2Unorm(copy(bytes)),
            TextureFormat::R11G11B10Float => Self::R11G11B10Float(copy(bytes)),
            TextureFormat::R16Float => Self::R16Float(copy(bytes)),
        })
    }
}
pub struct TextureMip {
    pub width: u32,
    pub height: u32,
    pub pixels: TextureTexels,
}
#[derive(Clone)]
pub struct Texture2D {
    pub(crate) levels: Arc<[TextureMip]>,
    pub(crate) address: [TextureAddress; 2],
}
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum TextureAddress {
    #[default]
    Clamp,
    Repeat,
}
/// 原CPU资源的拥有输入；变体保留原不可变像素所有者。
#[derive(Clone)]
pub enum TextureInput {
    D2(Texture2D),
    D3(Texture3D),
}
impl From<Texture2D> for TextureInput { fn from(value: Texture2D) -> Self { Self::D2(value) } }
impl From<Texture3D> for TextureInput { fn from(value: Texture3D) -> Self { Self::D3(value) } }
impl TextureInput {
    pub fn dimension(&self) -> blanguage::ast::TextureDimension {
        match self { Self::D2(_) => blanguage::ast::TextureDimension::D2, Self::D3(_) => blanguage::ast::TextureDimension::D3 }
    }
    pub(crate) fn format(&self) -> TextureFormat {
        match self { Self::D2(t) => t.format(), Self::D3(t) => t.format() }
    }
    fn mips(&self) -> MipLevels<'_> {
        match self {
            Self::D2(texture) => MipLevels::Two(&texture.levels),
            Self::D3(texture) => MipLevels::Three(&texture.levels),
        }
    }
}
#[repr(C)]
struct LevelDescriptor {
    extent: MipExtent,
    pixels: *const u8,
}
#[repr(C)]
pub(crate) struct TextureDescriptor {
    levels: u32,
    address: u32,
    mips: *const LevelDescriptor,
    format: u32,
}
/// 同步CPU调用借用的实际描述；不取得像素或mip的释放权。
#[derive(Clone, Copy)]
pub struct CpuTextureBinding<'a> {
    dimension: blanguage::ast::TextureDimension,
    descriptor: &'a TextureDescriptor,
}
impl CpuTextureBinding<'_> {
    /// # Safety
    /// descriptor为声明维度的原有效CPU纹理描述，mip及像素保持至全部同步消费者结束。
    /// 描述满足现行纹理ABI；本借用不接收原资源的释放权。
    pub unsafe fn from_raw<'a>(dimension: blanguage::ast::TextureDimension, descriptor: *const u32) -> CpuTextureBinding<'a> {
        CpuTextureBinding { dimension, descriptor: unsafe { &*descriptor.cast::<TextureDescriptor>() } }
    }
    pub(crate) fn dimension(&self) -> blanguage::ast::TextureDimension { self.dimension }
    pub(crate) fn format_code(&self) -> u32 { self.descriptor.format }
    pub(crate) fn pointer(&self) -> *mut u32 { (self.descriptor as *const TextureDescriptor).cast_mut().cast() }
}
#[repr(C)]
struct CpuTextureShape {
    levels: u32,
    addressing: [u32; 3],
    format: u32,
}

#[repr(C)]
struct CpuTextureSource {
    context: *const c_void,
    shape: unsafe extern "C-unwind" fn(*const c_void, usize) -> CpuTextureShape,
    mip: unsafe extern "C-unwind" fn(*const c_void, usize, u32) -> LevelDescriptor,
}

unsafe extern "C-unwind" {
    #[link_name = "codec.type_layout::describe_cpu_textures"]
    fn describe_cpu_textures(count: usize, source: CpuTextureSource, descriptions: *mut TextureDescriptor,
        levels: *mut LevelDescriptor);
}

unsafe extern "C-unwind" fn cpu_texture_shape(context: *const c_void, texture: usize) -> CpuTextureShape {
    let inputs = unsafe { *context.cast::<&[TextureInput]>() };
    let input = &inputs[texture];
    let mode = match input {
        TextureInput::D2(texture) => [texture.address[0], texture.address[1], TextureAddress::Clamp],
        TextureInput::D3(texture) => texture.address,
    };
    CpuTextureShape {
        levels: input.mips().len() as u32,
        addressing: mode.map(|mode| u32::from(mode == TextureAddress::Repeat)),
        format: input.format() as u32,
    }
}

unsafe extern "C-unwind" fn cpu_texture_mip(context: *const c_void, texture: usize, mip: u32) -> LevelDescriptor {
    let inputs = unsafe { *context.cast::<&[TextureInput]>() };
    let (extent, pixels) = inputs[texture].mips().get(mip as usize);
    LevelDescriptor { extent, pixels: pixels.as_bytes().as_ptr() }
}

/// 原CPU纹理的同步描述拥有者；显式借用像素输入，不能早于其结束该借用。
pub struct CpuTextures<'a> {
    inputs: &'a [TextureInput],
    _levels: Vec<LevelDescriptor>,
    descriptors: Vec<TextureDescriptor>,
}
impl<'a> CpuTextures<'a> {
    pub fn new(textures: &'a [TextureInput]) -> Self {
        let level_count = textures.iter().map(|texture| texture.mips().len()).sum();
        let mut levels = Vec::with_capacity(level_count);
        let mut descriptors = Vec::with_capacity(textures.len());
        let source = CpuTextureSource {
            context: std::ptr::from_ref(&textures).cast(),
            shape: cpu_texture_shape,
            mip: cpu_texture_mip,
        };
        // B initializes each final description and level. The level buffer is
        // never resized after its addresses are published in the descriptions.
        unsafe {
            describe_cpu_textures(textures.len(), source, descriptors.as_mut_ptr(), levels.as_mut_ptr());
            levels.set_len(level_count);
            descriptors.set_len(textures.len());
        }
        Self { inputs: textures, _levels: levels, descriptors }
    }
    pub fn bindings(&self) -> Vec<CpuTextureBinding<'_>> {
        self.descriptors.iter().zip(self.inputs).map(|(descriptor, input)|
            CpuTextureBinding { dimension: input.dimension(), descriptor }).collect()
    }
}
#[repr(C)]
struct MipExtent([u32; 3]);

unsafe extern "C" {
    #[link_name = "codec.type_layout::mip_level_count"]
    fn native_mip_level_count(base: MipExtent) -> u32;

    #[link_name = "codec.type_layout::mip_extent"]
    fn native_mip_extent(base: MipExtent, level: u32) -> MipExtent;
}

pub(crate) fn mip_level_count(base: [u32; 3]) -> usize {
    unsafe { native_mip_level_count(MipExtent(base)) as usize }
}

pub(crate) fn mip_extent(base: [u32; 3], level: u32) -> [u32; 3] {
    unsafe { native_mip_extent(MipExtent(base), level).0 }
}

#[allow(dead_code)] // Computed by the B mip validator.
#[repr(u32)]
enum TextureMipStatus { Valid, EmptyExtent, Overflow, Extent, TooMany }

#[repr(C)]
struct TextureMipResult { bytes: usize, status: TextureMipStatus }

#[repr(C)]
struct TextureMipLayout { levels: usize, next: MipExtent }

struct MipLayout<const D: usize>(TextureMipLayout);

fn mip_layout_error(dimensions: u32) -> &'static str {
    if dimensions == 2 { "纹理尺寸、格式或负载不满足原生采样ABI" }
    else { "三维纹理尺寸、格式或负载不满足原生图像布局" }
}

fn mip_error(status: TextureMipStatus, dimensions: u32) -> crate::DataFileError {
    error(match status {
        TextureMipStatus::EmptyExtent => mip_layout_error(dimensions),
        TextureMipStatus::Overflow => "纹理层大小溢出",
        TextureMipStatus::Extent if dimensions == 2 => "mip尺寸必须逐级减半并至少保留一个texel",
        TextureMipStatus::Extent => "mip尺寸必须逐轴减半并至少保留一个texel",
        TextureMipStatus::TooMany => "mip层数超过基础尺寸的完整链",
        TextureMipStatus::Valid => unreachable!(),
    })
}

impl<const D: usize> MipLayout<D> {
    fn new(levels: usize) -> Result<Self> {
        if levels == 0 {
            return Err(error("纹理至少需要一个mip层"));
        }
        Ok(Self(TextureMipLayout { levels, next: MipExtent([0; 3]) }))
    }

    fn check(&mut self, dimensions: [u32; 3], format: TextureFormat, pixels: &TextureTexels) -> Result<()> {
        if pixels.format() != format {
            return Err(error(mip_layout_error(D as u32)));
        }
        let mip = unsafe { texture_mip_accept(&mut self.0, MipExtent(dimensions), format.texel_bytes()) };
        if !matches!(mip.status, TextureMipStatus::Valid) {
            return Err(mip_error(mip.status, D as u32));
        }
        if pixels.as_bytes().len() != mip.bytes {
            return Err(error(mip_layout_error(D as u32)));
        }
        Ok(())
    }
}
impl Texture2D {
    pub fn new(levels: Vec<TextureMip>) -> Result<Self> {
        let mut layout = MipLayout::<2>::new(levels.len())?;
        let format = levels[0].pixels.format();
        for level in &levels {
            layout.check([level.width, level.height, 1], format, &level.pixels)?;
        }
        Ok(Self {
            levels: levels.into(),
            address: [TextureAddress::Clamp; 2],
        })
    }
    pub fn with_address(mut self, u: TextureAddress, v: TextureAddress) -> Self {
        self.address = [u, v];
        self
    }
    pub fn address(&self) -> [TextureAddress; 2] {
        self.address
    }
    pub fn format(&self) -> TextureFormat {
        self.levels[0].pixels.format()
    }
    pub fn dimensions(&self) -> [u32; 2] {
        [self.levels[0].width, self.levels[0].height]
    }
    pub fn mip_count(&self) -> u32 {
        self.levels.len() as u32
    }
    pub fn mip(&self, level: usize) -> Option<&TextureMip> {
        self.levels.get(level)
    }
    pub fn write(&self, path: &Path) -> Result<()> {
        write_texture_file(path, 2, self.format(), self.mip_count(), MipLevels::Two(&self.levels))
    }

    pub fn read(path: &Path) -> Result<Self> {
        let ReadMipLevels::Two(levels) = TextureFile::read(path, ReadMipLevels::Two(Vec::new()))? else { unreachable!() };
        Ok(Self { levels: levels.into(), address: [TextureAddress::Clamp; 2] })
    }
}

#[allow(dead_code)] // Computed by the B file reader.
#[repr(u32)]
enum BltexStatus { Valid, Input, Magic, Version, Dimension, Empty, EmptyExtent, Overflow, Extent, TooMany, Short, Extra }

#[repr(C)]
struct BltexInput {
    context: *mut c_void,
    read_exact: unsafe extern "C-unwind" fn(*mut c_void, *mut u8, usize) -> u32,
    select_format: unsafe extern "C-unwind" fn(*mut c_void, u32) -> usize,
    begin: unsafe extern "C-unwind" fn(*mut c_void),
    reserve: unsafe extern "C-unwind" fn(*mut c_void, usize) -> *mut u8,
    commit: unsafe extern "C-unwind" fn(*mut c_void, MipExtent),
    tail: unsafe extern "C-unwind" fn(*mut c_void) -> crate::FileTail,
}

#[repr(C)]
struct BltexMipInput {
    extent: MipExtent,
    pixels: *const u8,
    bytes: usize,
}

#[repr(C)]
struct BltexSource {
    context: *const c_void,
    mip: unsafe extern "C-unwind" fn(*const c_void, u32) -> BltexMipInput,
}

unsafe extern "C-unwind" {
    #[link_name = "codec.value_format::texture_mip_accept"]
    fn texture_mip_accept(layout: &mut TextureMipLayout, extent: MipExtent, stride: usize) -> TextureMipResult;

    #[link_name = "codec.value_format::read_bltex"]
    fn read_bltex(dimensions: u32, bytes: u64, disk: u32, input: BltexInput) -> BltexStatus;

    #[link_name = "codec.value_format::write_bltex"]
    fn write_bltex(dimensions: u32, format: u32, count: u32, source: BltexSource, output: crate::FileWriteHost) -> u32;
}

enum ReadMipLevels { Two(Vec<TextureMip>), Three(Vec<TextureMip3D>) }
enum MipLevels<'a> { Two(&'a [TextureMip]), Three(&'a [TextureMip3D]) }
impl<'a> MipLevels<'a> {
    fn len(&self) -> usize {
        match self { Self::Two(mips) => mips.len(), Self::Three(mips) => mips.len() }
    }

    fn get(&self, index: usize) -> (MipExtent, &'a TextureTexels) {
        match self {
            Self::Two(mips) => {
                let mip = &mips[index];
                (MipExtent([mip.width, mip.height, 1]), &mip.pixels)
            }
            Self::Three(mips) => {
                let mip = &mips[index];
                (MipExtent([mip.width, mip.height, mip.depth]), &mip.pixels)
            }
        }
    }
}


struct TextureFile {
    file: File,
    levels: ReadMipLevels,
    format: Option<TextureFormat>,
    pending: Option<TextureTexels>,
    failure: Option<crate::DataFileError>,
}

impl TextureFile {
    fn read(path: &Path, levels: ReadMipLevels) -> Result<ReadMipLevels> {
        let dimensions = match &levels { ReadMipLevels::Two(_) => 2, ReadMipLevels::Three(_) => 3 };
        let file = File::open(path)?;
        let length = crate::disk_file_length(&file)?;
        let mut source = Self { file, levels, format: None, pending: None, failure: None };
        let input = BltexInput {
            context: std::ptr::from_mut(&mut source).cast(),
            read_exact: read_bltex_bytes,
            select_format: select_bltex_format,
            begin: begin_bltex_mip,
            reserve: reserve_bltex_bytes,
            commit: commit_bltex_mip,
            tail: finish_bltex_input,
        };
        match unsafe { read_bltex(dimensions, length.unwrap_or(0), u32::from(length.is_some()), input) } {
            BltexStatus::Valid => Ok(source.levels),
            BltexStatus::Input => Err(source.failure.unwrap()),
            BltexStatus::Magic => Err(error("不是BLTEX资产")),
            BltexStatus::Version if dimensions == 3 => Err(error("不支持的三维BLTEX版本")),
            BltexStatus::Version => Err(error("不支持的BLTEX版本")),
            BltexStatus::Dimension => Err(error("BLTEX体资产需要三维图像")),
            BltexStatus::Empty => Err(error("纹理至少需要一个mip层")),
            BltexStatus::Short => Err(error("纹理文件不完整")),
            BltexStatus::Extra => Err(error("纹理文件有未声明的尾部数据")),
            BltexStatus::EmptyExtent => Err(mip_error(TextureMipStatus::EmptyExtent, dimensions)),
            BltexStatus::Overflow => Err(mip_error(TextureMipStatus::Overflow, dimensions)),
            BltexStatus::Extent => Err(mip_error(TextureMipStatus::Extent, dimensions)),
            BltexStatus::TooMany => Err(mip_error(TextureMipStatus::TooMany, dimensions)),
        }
    }
}

unsafe extern "C-unwind" fn read_bltex_bytes(context: *mut c_void, bytes: *mut u8, length: usize) -> u32 {
    let source = unsafe { &mut *context.cast::<TextureFile>() };
    let output = unsafe { std::slice::from_raw_parts_mut(bytes, length) };
    match source.file.read_exact(output) {
        Ok(()) => 1,
        Err(failure) => {
            source.failure = Some(if failure.kind() == ErrorKind::UnexpectedEof {
                error("纹理文件不完整")
            } else { failure.into() });
            0
        }
    }
}

unsafe extern "C-unwind" fn select_bltex_format(context: *mut c_void, code: u32) -> usize {
    let source = unsafe { &mut *context.cast::<TextureFile>() };
    let Some(format) = TextureFormat::from_code(code) else {
        source.failure = Some(error("未知BLTEX texel格式"));
        return 0;
    };
    source.format = Some(format);
    format.texel_bytes()
}

unsafe extern "C-unwind" fn begin_bltex_mip(context: *mut c_void) {
    let source = unsafe { &mut *context.cast::<TextureFile>() };
    source.pending = Some(match source.format.unwrap() {
        TextureFormat::Rgba32Float => TextureTexels::Rgba32Float(Vec::new()),
        TextureFormat::Rgba8Unorm => TextureTexels::Rgba8Unorm(Vec::new()),
        TextureFormat::Rgba8Srgb => TextureTexels::Rgba8Srgb(Vec::new()),
        TextureFormat::R8Unorm => TextureTexels::R8Unorm(Vec::new()),
        TextureFormat::Rg16Unorm => TextureTexels::Rg16Unorm(Vec::new()),
        TextureFormat::Rgb10A2Unorm => TextureTexels::Rgb10A2Unorm(Vec::new()),
        TextureFormat::R11G11B10Float => TextureTexels::R11G11B10Float(Vec::new()),
        TextureFormat::R16Float => TextureTexels::R16Float(Vec::new()),
    });
}

unsafe extern "C-unwind" fn reserve_bltex_bytes(context: *mut c_void, bytes: usize) -> *mut u8 {
    fn extend<T: Copy + Default>(values: &mut Vec<T>, bytes: usize) -> Result<*mut u8> {
        let count = bytes / std::mem::size_of::<T>();
        let start = values.len();
        values.try_reserve(count)?;
        values.resize(start + count, T::default());
        Ok(values[start..].as_mut_ptr().cast())
    }
    let source = unsafe { &mut *context.cast::<TextureFile>() };
    // Each format's texels have no padding and every raw bit pattern is valid.
    let destination = match source.pending.as_mut().unwrap() {
        TextureTexels::Rgba32Float(values) => extend(values, bytes),
        TextureTexels::Rgba8Unorm(values) | TextureTexels::Rgba8Srgb(values) => extend(values, bytes),
        TextureTexels::R8Unorm(values) => extend(values, bytes),
        TextureTexels::Rg16Unorm(values) => extend(values, bytes),
        TextureTexels::Rgb10A2Unorm(values) | TextureTexels::R11G11B10Float(values) => extend(values, bytes),
        TextureTexels::R16Float(values) => extend(values, bytes),
    };
    match destination {
        Ok(span) => span,
        Err(failure) => {
            source.failure = Some(failure);
            std::ptr::null_mut()
        }
    }
}

unsafe extern "C-unwind" fn commit_bltex_mip(context: *mut c_void, extent: MipExtent) {
    let source = unsafe { &mut *context.cast::<TextureFile>() };
    let MipExtent([width, height, depth]) = extent;
    let pixels = source.pending.take().unwrap();
    match &mut source.levels {
        ReadMipLevels::Two(levels) => levels.push(TextureMip { width, height, pixels }),
        ReadMipLevels::Three(levels) => levels.push(TextureMip3D { width, height, depth, pixels }),
    }
}

unsafe extern "C-unwind" fn finish_bltex_input(context: *mut c_void) -> crate::FileTail {
    let source = unsafe { &mut *context.cast::<TextureFile>() };
    match source.file.read_exact(&mut [0]) {
        Ok(()) => crate::FileTail::Extra,
        Err(failure) if failure.kind() == ErrorKind::UnexpectedEof => crate::FileTail::End,
        Err(failure) => {
            source.failure = Some(failure.into());
            crate::FileTail::Error
        }
    }
}

unsafe extern "C-unwind" fn bltex_mip(context: *const c_void, index: u32) -> BltexMipInput {
    let levels = unsafe { &*context.cast::<MipLevels<'_>>() };
    let (extent, pixels) = levels.get(index as usize);
    let pixels = pixels.as_bytes();
    BltexMipInput { extent, pixels: pixels.as_ptr(), bytes: pixels.len() }
}

fn write_texture_file(path: &Path, dimensions: u32, format: TextureFormat, count: u32, mips: MipLevels<'_>) -> Result<()> {
    let mut output = crate::DataFileOutput::create(path)?;
    let source = BltexSource { context: std::ptr::from_ref(&mips).cast(), mip: bltex_mip };
    let ok = unsafe { write_bltex(dimensions, format as u32, count, source, output.host()) };
    output.finish(ok)
}

/// x连续、其次y、最后z；pixels持有原格式的实际体数据。
pub struct TextureMip3D {
    pub width: u32,
    pub height: u32,
    pub depth: u32,
    pub pixels: TextureTexels,
}
/// 不可变三维体资产；克隆只共享同一原mip存储，不生成二维图集或解码镜像。
#[derive(Clone)]
pub struct Texture3D {
    pub(crate) levels: Arc<[TextureMip3D]>,
    pub(crate) address: [TextureAddress; 3],
}
impl Texture3D {
    pub fn new(levels: Vec<TextureMip3D>) -> Result<Self> {
        let mut layout = MipLayout::<3>::new(levels.len())?;
        let format = levels[0].pixels.format();
        for level in &levels {
            layout.check([level.width, level.height, level.depth], format, &level.pixels)?;
        }
        Ok(Self { levels: levels.into(), address: [TextureAddress::Clamp; 3] })
    }
    pub fn with_address(mut self, u: TextureAddress, v: TextureAddress, w: TextureAddress) -> Self {
        self.address = [u, v, w];
        self
    }
    pub fn address(&self) -> [TextureAddress; 3] { self.address }
    pub fn format(&self) -> TextureFormat { self.levels[0].pixels.format() }
    pub fn dimensions(&self) -> [u32; 3] {
        [self.levels[0].width, self.levels[0].height, self.levels[0].depth]
    }
    pub fn mip_count(&self) -> u32 { self.levels.len() as u32 }
    pub fn mip(&self, level: usize) -> Option<&TextureMip3D> { self.levels.get(level) }
    /// BLTEX3交接三维mip与原通道位；寻址配置属于使用方，不写入资产。
    pub fn write(&self, path: &Path) -> Result<()> {
        write_texture_file(path, 3, self.format(), self.mip_count(), MipLevels::Three(&self.levels))
    }

    pub fn read(path: &Path) -> Result<Self> {
        let ReadMipLevels::Three(levels) = TextureFile::read(path, ReadMipLevels::Three(Vec::new()))? else { unreachable!() };
        Ok(Self { levels: levels.into(), address: [TextureAddress::Clamp; 3] })
    }
}
