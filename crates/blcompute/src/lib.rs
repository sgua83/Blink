//! 编译程序的设备执行、数据存储与生命周期所有者。
pub mod application;
mod asset_file;
mod bindings;
mod library;
pub mod cpu;
pub mod ffi;
mod texture;
mod views;
pub use texture::{Texture2D, Texture3D, TextureAddress, TextureFormat, TextureMip, TextureMip3D, TextureTexels};
pub mod vulkan;
pub use bindings::{DomainBindings, DomainRelation, DomainStorage};
use blanguage::ir::{ExecutionPlan, ProgramInterface, Ty};
use asset_file::{AssetFile, FileLength, FileTail, FileWriteHost, asset_length, asset_read_exact, asset_tail};
pub use views::{DatasetView, ReadDataset, ViewBinding};
pub type Result<T> = std::result::Result<T, Box<dyn std::error::Error + Send + Sync>>;
pub(crate) fn error(message: impl Into<String>) -> Box<dyn std::error::Error + Send + Sync> {
    std::io::Error::other(message.into()).into()
}

pub use blanguage::resource::Value;

/// 同步读取原CPU数据字存储所得的字节快照；不持有存储或OS堆状态。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct DatasetMemory {
    /// count * stride，包含声明布局与记录步长中的填充。
    pub logical_bytes: u64,
    /// Vec<u32>当前长度，包含最后一个存储字的尾填充。
    pub stored_bytes: u64,
    /// Vec<u32>当前可用容量；不包含分配器开销或OS页承诺。
    pub capacity_bytes: u64,
}

#[allow(dead_code)] // Produced by the B file reader.
#[repr(u32)]
enum BldataStatus { Valid, Magic, Version, Binding, Stride, Short, Extra, Platform }

#[repr(C)]
struct BldataLayout { valid: u32, stride: u32 }

type DataFileSlot = *mut std::ffi::c_void;
type DataFileError = Box<dyn std::error::Error + Send + Sync>;

#[repr(C)]
struct BldataInput {
    context: DataFileSlot,
    read_exact: unsafe extern "C-unwind" fn(DataFileSlot, *mut u8, usize) -> u32,
    layout: unsafe extern "C-unwind" fn(DataFileSlot) -> BldataLayout,
    length: unsafe extern "C-unwind" fn(DataFileSlot) -> FileLength,
    allocate: unsafe extern "C-unwind" fn(DataFileSlot, u32) -> *mut u8,
    tail: unsafe extern "C-unwind" fn(DataFileSlot) -> FileTail,
}

unsafe extern "C-unwind" {
    #[link_name = "codec.value_format::read_bldata"]
    fn read_bldata(input: BldataInput, little_endian: u32) -> BldataStatus;

    #[link_name = "codec.value_format::write_bldata"]
    fn write_bldata(output: FileWriteHost, count: u32, stride: u32, steps: u32,
        words: *const u32, little_endian: u32) -> u32;
}

#[repr(C)]
struct DataFileInput<'a> {
    file: AssetFile,
    program: &'a dyn ProgramInterface,
    binding: usize,
    ty: Option<&'a Ty>,
    data: Option<Dataset>,
    failure: Option<DataFileError>,
}

unsafe extern "C-unwind" fn bldata_read_layout(context: DataFileSlot) -> BldataLayout {
    let input = unsafe { &mut *context.cast::<DataFileInput<'_>>() };
    match input.program.buffers().get(input.binding) {
        Some(binding) => {
            let ty = &binding.ty;
            input.ty = Some(ty);
            BldataLayout { valid: 1, stride: blanguage::ir::align_up(ty.size, ty.align) }
        }
        None => BldataLayout { valid: 0, stride: 0 },
    }
}

unsafe extern "C-unwind" fn bldata_allocate(context: DataFileSlot, count: u32) -> *mut u8 {
    let input = unsafe { &mut *context.cast::<DataFileInput<'_>>() };
    match Dataset::with_type(input.ty.unwrap().clone(), count) {
        Ok(data) => input.data.insert(data).words.as_mut_ptr().cast(),
        Err(failure) => {
            input.failure = Some(failure);
            std::ptr::null_mut()
        }
    }
}

pub struct Dataset {
    pub(crate) ty: Ty,
    pub(crate) stride: u32,
    pub(crate) count: u32,
    pub(crate) words: Vec<u32>,
    pub(crate) views: views::Views<ReadDataset>,
}
impl Dataset {
    /// 接收生产者的实际记录数量和打包存储；末字填充不成为额外记录，不复制数据。
    pub fn from_words(
        program: &dyn ProgramInterface,
        binding: usize,
        count: u32,
        words: Vec<u32>,
    ) -> Result<Self> {
        let b = program
            .buffers()
            .get(binding)
            .ok_or_else(|| error("数据绑定编号越界"))?;
        if words.len() != (b.stride as usize * count as usize).div_ceil(4) {
            return Err(error("打包数据长度与记录数量不符"));
        }
        Ok(Self {
            ty: b.ty.clone(),
            stride: b.stride,
            count,
            words,
            views: views::Views::default(),
        })
    }
    pub fn new(program: &dyn ProgramInterface, binding: usize, count: u32) -> Result<Self> {
        let b = program
            .buffers()
            .get(binding)
            .ok_or_else(|| error("数据绑定编号越界"))?;
        Self::with_type(b.ty.clone(), count)
    }
    pub fn for_view(
        program: &dyn ProgramInterface,
        binding: usize,
        field: &str,
        count: u32,
    ) -> Result<Self> {
        let b = program
            .buffers()
            .get(binding)
            .ok_or_else(|| error("数据绑定编号越界"))?;
        let (_, view) =
            b.ty.field(field)
                .ok_or_else(|| error(format!("未知 view 字段 {field}")))?;
        let mut ty = view
            .view
            .as_deref()
            .ok_or_else(|| error(format!("{field} 不是 view")))?
            .clone();
        ty.complete_value_layout();
        Self::with_type(ty, count)
    }
    pub(crate) fn with_type(ty: Ty, count: u32) -> Result<Self> {
        let stride = blanguage::ir::align_up(ty.size, ty.align);
        let bytes = stride as usize * count as usize;
        let mut words = Vec::new();
        words.try_reserve_exact(bytes.div_ceil(4))?;
        words.resize(bytes.div_ceil(4), 0);
        Ok(Self {
            ty,
            stride,
            count,
            words,
            views: views::Views::default(),
        })
    }
    /// BLDATA v1 保存编译布局下的完整记录；类型来自程序，不从文件生成另一份 schema。
    pub fn read_data(
        program: &dyn ProgramInterface,
        binding: usize,
        path: &std::path::Path,
    ) -> Result<Self> {
        let mut input = DataFileInput {
            file: AssetFile::open(path, false)?, program, binding, ty: None, data: None, failure: None,
        };
        let host = BldataInput {
            context: std::ptr::from_mut(&mut input).cast(),
            read_exact: asset_read_exact,
            layout: bldata_read_layout,
            length: asset_length,
            allocate: bldata_allocate,
            tail: asset_tail,
        };
        match unsafe { read_bldata(host, u32::from(cfg!(target_endian = "little"))) } {
            BldataStatus::Valid => Ok(input.data.unwrap()),
            BldataStatus::Magic => Err(error("不是 BLDATA 数据")),
            BldataStatus::Version => Err(error("不支持的 BLDATA 版本")),
            BldataStatus::Binding => Err(error("数据绑定编号越界")),
            BldataStatus::Stride => Err(error("BLDATA 步长与编译布局不一致")),
            BldataStatus::Extra => Err(error("BLDATA 包含未声明的记录")),
            BldataStatus::Short => Err(std::io::Error::new(
                std::io::ErrorKind::UnexpectedEof, "failed to fill whole buffer",
            ).into()),
            BldataStatus::Platform => Err(input.failure.unwrap_or_else(|| input.file.error().into())),
        }
    }
    pub fn write_data(&self, path: &std::path::Path, steps: u32) -> Result<()> {
        let mut output = AssetFile::open(path, true)?;
        let ok = unsafe {
            write_bldata(output.writer(), self.count, self.stride, steps, self.words.as_ptr(),
                u32::from(cfg!(target_endian = "little")))
        };
        output.finish(ok)
    }
    pub fn words(&self) -> &[u32] {
        &self.words
    }
    /// 取得原始可写存储会放弃已绑定视图；执行前须通过 with_views 显式重新绑定。
    pub fn words_mut(&mut self) -> &mut [u32] {
        self.views.clear();
        &mut self.words
    }
    /// 按需读取当前唯一字存储；不遍历view来源、不复制记录或维持累计计数。
    pub fn memory(&self) -> DatasetMemory {
        DatasetMemory {
            logical_bytes: u64::from(self.count) * u64::from(self.stride),
            stored_bytes: self.words.len() as u64 * std::mem::size_of::<u32>() as u64,
            capacity_bytes: self.words.capacity() as u64 * std::mem::size_of::<u32>() as u64,
        }
    }
    /// 借用同一数据存储的原类型布局；记录步幅仍由stride交付。
    pub fn layout(&self) -> &Ty {
        &self.ty
    }
    pub fn count(&self) -> u32 {
        self.count
    }
    pub fn stride(&self) -> u32 {
        self.stride
    }
    pub fn field_offset(&self, name: &str) -> Result<u32> {
        self.ty
            .field(name)
            .map(|(offset, _)| offset)
            .ok_or_else(|| error(format!("未知字段 {name}")))
    }
    /// 按声明布局写入记录的单标量字段，保持未改变的view绑定及其来源。
    pub fn set_scalar(&mut self, index: u32, name: &str, value: Value) -> Result<()> {
        if index >= self.count {
            return Err(error("数据集记录下标越界"));
        }
        let stride = self.stride as usize;
        let start = index as usize * stride;
        let (offset, ty) = self.ty
            .field_at(name, &self.words[start / 4..(start + stride).div_ceil(4)])
            .ok_or_else(|| error(format!("未知或未激活的字段 {name}")))?;
        let value = unsafe { read_execution_value(&value) };
        if !matches!(ty.components.as_slice(), [(scalar, 0)] if *scalar as u32 == value.scalar)
            || ty.size != value.size
        {
            return Err(error(format!("字段 {name} 的标量类型与值不匹配")));
        }
        let byte = start + offset as usize;
        let first = byte / 4;
        let count = if value.size == 8 { 2 } else { 1 };
        let words = &mut self.words[first..first + count];
        unsafe { write_execution_scalar(words.as_mut_ptr(), byte % 4, value) };
        Ok(())
    }
}
#[repr(C)]
struct ExecutionArgumentScalar { bits: u64, scalar: u32, size: u32 }

unsafe extern "C" {
    #[link_name = "codec.type_layout::read_execution_value"]
    fn read_execution_value(value: *const Value) -> ExecutionArgumentScalar;
    #[link_name = "codec.type_layout::write_execution_scalar"]
    fn write_execution_scalar(words: *mut u32, offset: usize, value: ExecutionArgumentScalar);
}

pub(crate) fn arguments<'a, I>(program: &ExecutionPlan, shapes: I, values: &[Value]) -> Result<Vec<u32>>
where
    I: ExactSizeIterator<Item = (&'a Ty, u32, Option<u32>)>,
{
    program.prepare_arguments(shapes, values).map_err(error)
}
