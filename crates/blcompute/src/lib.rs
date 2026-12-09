//! 编译程序的设备执行、数据存储与生命周期所有者。
pub mod application;
mod bindings;
pub mod cpu;
pub mod ffi { pub use crate::application::abi::library::*; }
#[cfg(feature = "gpu-library")]
pub mod gpu_plugin {
    pub use blanguage::resource::load_gpu_input as load;
}
mod texture;
mod views;
pub use texture::{Texture2D, Texture3D, TextureAddress, TextureFormat, TextureMip, TextureMip3D, TextureTexels};
pub mod vulkan;
#[cfg(feature = "compiler")]
#[doc(hidden)]
pub mod compiler_devices;
pub use bindings::{DomainBindings, DomainRelation, DomainStorage};
use blanguage::ir::{ExecutionPlan, ProgramInterface, Ty};
use std::{io, mem::ManuallyDrop, ops::{Deref, DerefMut}, ptr::NonNull};
pub use views::{DatasetView, ReadDataset, ViewBinding};
type DataFileError = Box<dyn std::error::Error + Send + Sync>;
pub type Result<T> = std::result::Result<T, DataFileError>;
pub(crate) fn error(message: impl Into<String>) -> Box<dyn std::error::Error + Send + Sync> {
    std::io::Error::other(message.into()).into()
}

pub use blanguage::resource::Value;

/// 同步读取原CPU数据字存储所得的字节快照；不持有存储或OS堆状态。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct DatasetMemory {
    /// count * stride，包含声明布局与记录步长中的填充。
    pub logical_bytes: u64,
    /// 当前存储长度，包含最后一个存储字的尾填充。
    pub stored_bytes: u64,
    /// 当前可用容量；不包含分配器开销或OS页承诺。
    pub capacity_bytes: u64,
}

#[repr(u32)]
#[allow(dead_code)] // Produced by the B file owner.
enum FailureKind {
    None,
    System,
    UnexpectedEnd,
    InvalidName,
    WriteZero,
}

#[repr(C)]
struct AssetFailure {
    kind: FailureKind,
    code: u32,
}

impl AssetFailure {
    fn finish(self) -> Result<()> {
        let failure = match self.kind {
            FailureKind::None => return Ok(()),
            FailureKind::System => io::Error::from_raw_os_error(self.code as i32),
            FailureKind::UnexpectedEnd => io::Error::new(io::ErrorKind::UnexpectedEof, "failed to fill whole buffer"),
            FailureKind::InvalidName => io::Error::new(io::ErrorKind::InvalidInput, "strings passed to WinAPI cannot contain NULs"),
            FailureKind::WriteZero => io::Error::new(io::ErrorKind::WriteZero, "failed to write whole buffer"),
        };
        Err(failure.into())
    }
}

fn asset_path(path: &std::path::Path) -> Vec<u16> {
    use std::os::windows::ffi::OsStrExt;
    let mut units: Vec<u16> = path.as_os_str().encode_wide().collect();
    units.push(0);
    units
}

#[repr(C)]
struct BldataLayout { valid: u32, size: u32, alignment: u32 }

#[repr(C)]
struct BldataRead {
    error: *mut std::ffi::c_void,
    failure: AssetFailure,
    allocation: WordAllocation,
    count: u32,
    stride: u32,
}

unsafe extern "C-unwind" {
    #[link_name = "codec.asset_format::read_bldata"]
    fn read_bldata(path: *const u16, units: usize, layout: BldataLayout, little_endian: u32) -> BldataRead;

    #[link_name = "codec.asset_format::write_bldata"]
    fn write_bldata(path: *const u16, units: usize, count: u32, stride: u32, steps: u32,
        words: *const u32, little_endian: u32) -> AssetFailure;
}

#[repr(C)]
pub(crate) struct DatasetWords {
    data: *mut u32,
    count: usize,
    capacity: usize,
    external: u32,
}

// The unique owner permits writes only through its exclusive borrow.
unsafe impl Send for DatasetWords {}
unsafe impl Sync for DatasetWords {}

#[repr(u32)]
#[allow(dead_code)] // Returned by BMemory.
enum WordStatus { Ready, Capacity, Allocation }

impl WordStatus {
    fn finish(self) -> Result<()> {
        match self {
            Self::Ready => Ok(()),
            Self::Capacity => Err(error("数据字节数超出主机存储范围")),
            Self::Allocation => Err(io::Error::from(io::ErrorKind::OutOfMemory).into()),
        }
    }
}

#[repr(C)]
struct WordAllocation { storage: DatasetWords, status: WordStatus }

type ReleaseExternal = unsafe extern "C" fn(*mut u32, usize, usize);

unsafe extern "C" {
    #[link_name = "blink.windows.owned_words::matches_word_count"]
    fn matches_word_count(bytes: usize, count: usize) -> u32;
    #[link_name = "blink.windows.owned_words::allocate_words"]
    fn allocate_words(bytes: usize, zeroed: u32) -> WordAllocation;
    #[link_name = "blink.windows.owned_words::resize_words"]
    fn resize_words(owner: &mut DatasetWords, bytes: usize, release_external: ReleaseExternal) -> WordStatus;
    #[link_name = "blink.windows.owned_words::release_words"]
    fn release_words(owner: &DatasetWords, release_external: ReleaseExternal);
}

unsafe extern "C" fn release_vec(data: *mut u32, count: usize, capacity: usize) {
    drop(unsafe { Vec::from_raw_parts(data, count, capacity) });
}

impl DatasetWords {
    fn adopted(words: Vec<u32>) -> Self {
        let mut words = ManuallyDrop::new(words);
        Self { data: words.as_mut_ptr(), count: words.len(), capacity: words.capacity(), external: 1 }
    }

    /// The caller initializes every logical byte before borrowing nonzeroed words.
    pub(crate) unsafe fn allocate(bytes: usize, zeroed: bool) -> Result<Self> {
        let result = unsafe { allocate_words(bytes, u32::from(zeroed)) };
        result.status.finish()?;
        Ok(result.storage)
    }

    pub(crate) fn resize(&mut self, bytes: usize) -> Result<()> {
        unsafe { resize_words(self, bytes, release_vec) }.finish()
    }

    pub(crate) fn as_mut_ptr(&mut self) -> *mut u32 {
        NonNull::new(self.data).unwrap_or_else(NonNull::dangling).as_ptr()
    }
}

impl Drop for DatasetWords {
    fn drop(&mut self) { unsafe { release_words(self, release_vec); } }
}

impl Deref for DatasetWords {
    type Target = [u32];

    fn deref(&self) -> &[u32] {
        let data = NonNull::new(self.data).unwrap_or_else(NonNull::dangling).as_ptr();
        unsafe { std::slice::from_raw_parts(data, self.count) }
    }
}

impl DerefMut for DatasetWords {
    fn deref_mut(&mut self) -> &mut [u32] {
        let count = self.count;
        unsafe { std::slice::from_raw_parts_mut(self.as_mut_ptr(), count) }
    }
}

pub struct Dataset {
    pub(crate) ty: Ty,
    pub(crate) stride: u32,
    pub(crate) count: u32,
    pub(crate) words: DatasetWords,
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
        if unsafe { matches_word_count(b.stride as usize * count as usize, words.len()) } == 0 {
            return Err(error("打包数据长度与记录数量不符"));
        }
        Ok(Self {
            ty: b.ty.clone(),
            stride: b.stride,
            count,
            words: DatasetWords::adopted(words),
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
        let words = unsafe { DatasetWords::allocate(stride as usize * count as usize, true) }?;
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
        let ty = program.buffers().get(binding).map(|buffer| &buffer.ty);
        let layout = match ty {
            Some(ty) => BldataLayout { valid: 1, size: ty.size, alignment: ty.align },
            None => BldataLayout { valid: 0, size: 0, alignment: 0 },
        };
        let units = asset_path(path);
        let result = unsafe {
            read_bldata(units.as_ptr(), units.len() - 1, layout, u32::from(cfg!(target_endian = "little")))
        };
        result.allocation.status.finish()?;
        unsafe { application::abi::take_error(result.error)?; }
        result.failure.finish()?;
        Ok(Self {
            ty: ty.unwrap().clone(), stride: result.stride, count: result.count,
            words: result.allocation.storage, views: views::Views::default(),
        })
    }

    pub fn write_data(&self, path: &std::path::Path, steps: u32) -> Result<()> {
        let units = asset_path(path);
        unsafe {
            write_bldata(units.as_ptr(), units.len() - 1, self.count, self.stride, steps,
                self.words.as_ptr(), u32::from(cfg!(target_endian = "little")))
        }.finish()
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
            capacity_bytes: self.words.capacity as u64 * std::mem::size_of::<u32>() as u64,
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
        unsafe { application::abi::take_error(store_dataset_scalar(
            std::ptr::from_ref(&self.ty).cast(), self.words.as_mut_ptr(), self.count, self.stride, index, name.into(), &value,
            blanguage::ir::path_host(),
        )) }
    }
}

unsafe extern "C" {
    #[link_name = "codec.type_layout::store_dataset_scalar"]
    fn store_dataset_scalar(layout: *const std::ffi::c_void, data: *mut u32, count: u32, stride: u32, index: u32,
        name: views::ViewName, value: &Value, host: blanguage::ir::PathHost) -> *mut std::ffi::c_void;
}

pub(crate) fn arguments<'a, I>(program: &ExecutionPlan, shapes: I, values: &[Value]) -> Result<Vec<u32>>
where
    I: ExactSizeIterator<Item = (&'a Ty, u32, Option<u32>)>,
{
    program.prepare_arguments(shapes, values).map_err(error)
}
