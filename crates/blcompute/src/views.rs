//! 主机不可变存储持有真实子资源；CPU 物理地址只在绑定边界生成。
use crate::{Dataset, Result, application::abi::{create_error, store_host_error, take_error, take_host_error}};
use blanguage::ir::{PathHost, Ty, path_host};
use std::{ffi::c_void, mem::{align_of, size_of}, ptr::{self, NonNull}};

pub struct ReadDataset(NonNull<Dataset>);

// B owns the allocation and atomic references. The published dataset is immutable.
unsafe impl Send for ReadDataset {}
unsafe impl Sync for ReadDataset {}

unsafe extern "C" {
    #[link_name = "blink.windows.owned_words::new_shared_word_owner"]
    fn new_shared_word_owner(bytes: usize, alignment: usize) -> *mut c_void;
    #[link_name = "blink.windows.owned_words::retain_word_owner"]
    fn retain_word_owner(value: *mut c_void);
    #[link_name = "blink.windows.owned_words::release_word_owner"]
    fn release_word_owner(value: *mut c_void, destroy: unsafe extern "C" fn(*mut c_void));
}

unsafe extern "C" fn drop_dataset(value: *mut c_void) {
    unsafe { ptr::drop_in_place(value.cast::<Dataset>()); }
}

impl Clone for ReadDataset {
    fn clone(&self) -> Self {
        unsafe { retain_word_owner(self.0.as_ptr().cast()); }
        Self(self.0)
    }
}

impl Drop for ReadDataset {
    fn drop(&mut self) { unsafe { release_word_owner(self.0.as_ptr().cast(), drop_dataset); } }
}

impl ReadDataset {
    /// Takes a dataset whose actual view graph has already been established.
    pub(crate) fn from_closed_graph(data: Dataset) -> Self {
        unsafe {
            let value = new_shared_word_owner(size_of::<Dataset>(), align_of::<Dataset>()).cast::<Dataset>();
            value.write(data);
            Self(NonNull::new_unchecked(value))
        }
    }
    pub(crate) fn identity(&self) -> usize {
        ptr::from_ref(&**self) as usize
    }
    /// 原冻结存储直接作为 CPU read 绑定，保留实际来源与子资源。
    pub fn binding(&self) -> crate::cpu::CpuDataset {
        crate::cpu::CpuDataset::Read(self.clone())
    }
}

/// 每个记录按类型声明顺序索引真实来源；执行地址由此图降低，不反向解析地址。
pub(crate) struct Views<Source> {
    pub sources: Vec<Source>,
    // 按实际存储字偏移排序；仍由同一引用图持有原source索引。
    pub bindings: Vec<ViewEdge>,
}
impl<Source> Default for Views<Source> {
    fn default() -> Self {
        Self {
            sources: Vec::new(),
            bindings: Vec::new(),
        }
    }
}
impl<Source> Views<Source> {
    pub fn clear(&mut self) {
        self.bindings.clear();
        self.sources.clear();
    }
    pub fn encode<F: Fn(&Source) -> [u32; 6]>(&self, base_word: usize, words: &mut [u32], header: F) {
        struct Headers<'a, Source, F> { sources: &'a [Source], header: F }
        unsafe extern "C" fn read<Source, F: Fn(&Source) -> [u32; 6]>(
            context: *mut c_void, index: usize,
        ) -> ViewHeader {
            let input = unsafe { &*context.cast::<Headers<'_, Source, F>>() };
            ViewHeader((input.header)(&input.sources[index]))
        }
        let mut input = Headers { sources: &self.sources, header };
        let output = ViewWords { data: words.as_mut_ptr(), count: words.len() };
        let encoded = unsafe {
            encode_dataset_views(ViewEdges::borrow(&self.bindings), base_word,
                output, ptr::from_mut(&mut input).cast(), read::<Source, F>)
        };
        assert!(encoded != 0, "view header extends past its storage page");
    }
}

impl std::ops::Deref for ReadDataset {
    type Target = Dataset;
    fn deref(&self) -> &Dataset {
        unsafe { self.0.as_ref() }
    }
}

pub struct ViewBinding<'a, Source = ReadDataset> {
    pub record: u32,
    pub field: &'a str,
    pub source: Source,
}

/// 原CPU记录中一个实际view绑定的只读借用；不复制或保活来源。
#[derive(Clone, Copy)]
pub struct DatasetView<'a> {
    pub record: u32,
    /// 相对本条记录起点的字节偏移，沿原layout解释。
    pub offset: u32,
    pub source: &'a Dataset,
}

impl Dataset {
    /// 枚举原绑定图的实际边；同源多字段返回同一个Dataset借用。
    /// 没有绑定的原始字节不成为来源，不解析其中的地址来恢复拥有关系。
    pub fn view_bindings(&self) -> impl ExactSizeIterator<Item = DatasetView<'_>> {
        self.views.bindings.iter().map(|edge| {
            let (record, offset) = edge.coordinate(self.stride);
            DatasetView { record, offset, source: &self.views.sources[edge.source] }
        })
    }

    /// 按原字段路径和本条记录的实际活动载荷取得来源；无真实绑定时返回None。
    pub fn view_source(&self, record: u32, field: &str) -> Option<&Dataset> {
        let mut records = Records { ty: &self.ty, words: &self.words };
        let source = unsafe { dataset_view_source(
            records.borrow(self.stride as usize), self.count, record, ViewName::from(field), ViewEdges::borrow(&self.views.bindings),
        ) };
        self.views.sources.get(source).map(std::ops::Deref::deref)
    }

    /// 交还不可变共享所有权；子资源随真实引用持续存活。
    pub fn freeze(self) -> Result<ReadDataset> {
        self.require_views()?;
        Ok(ReadDataset::from_closed_graph(self))
    }

    /// 在原记录中编码主机引用，并持有去重的真实子资源；不复制子记录。
    /// 无view类型接受空绑定，保留原字节布局和记录数量。
    pub fn with_views(mut self, views: Vec<ViewBinding<'_>>) -> Result<Self> {
        let views = self.bind_views(views, |source| Ok((&source.ty, source.identity())))?;
        self.attach_views(views);
        Ok(self)
    }

    pub(crate) fn attach_views(&mut self, views: Views<ReadDataset>) {
        views.encode(0, self.words_mut(), |source| {
            let address = source.words.as_ptr() as usize as u64;
            [address as u32, (address >> 32) as u32, source.count, source.stride, 0, 0]
        });
        self.views = views;
    }

    pub(crate) fn bind_views<Source>(
        &self,
        views: Vec<ViewBinding<'_, Source>>,
        source: impl for<'a> Fn(&'a Source) -> Result<(&'a Ty, usize)>,
    ) -> Result<Views<Source>> {
        let mut records = Records { ty: &self.ty, words: &self.words };
        let count = views.len();
        let mut input = ViewBindings { views, source, sources: Vec::new() };
        let mut bindings = Vec::<ViewEdge>::with_capacity(count);
        let edges = ViewEdges { data: bindings.as_mut_ptr(), count };
        let result = unsafe { bind_dataset_views(records.borrow(self.stride as usize), self.count as usize, edges, input.host()) };
        result.into_result()?;
        unsafe { bindings.set_len(count); }
        Ok(Views { sources: input.sources, bindings })
    }

    pub(crate) fn require_views(&self) -> Result<()> {
        if self.views.sources.is_empty() {
            require_unbound_views(&self.ty, self.stride, &self.words)?;
        }
        Ok(())
    }
}

pub(crate) fn require_unbound_views(ty: &Ty, stride: u32, words: &[u32]) -> Result<()> {
    let mut records = Records { ty, words };
    unsafe { take_error(require_unbound_dataset_views(records.borrow(stride as usize))) }
}

#[repr(C)]
#[derive(Clone, Copy)]
pub(crate) struct ViewEdge { word: usize, pub source: usize }
impl ViewEdge {
    pub fn coordinate(self, stride: u32) -> (u32, u32) {
        let byte = self.word as u64 * 4;
        ((byte / u64::from(stride)) as u32, (byte % u64::from(stride)) as u32)
    }
}

#[repr(C)]
struct ViewEdges { data: *const ViewEdge, count: usize }
impl ViewEdges {
    fn borrow(edges: &[ViewEdge]) -> Self { Self { data: edges.as_ptr(), count: edges.len() } }
}
#[repr(C)]
struct ViewWords { data: *mut u32, count: usize }
#[repr(C)]
struct ViewHeader([u32; 6]);

type ViewEmit = unsafe extern "C" fn(*mut c_void, u32);
#[repr(C)]
struct ViewRecords {
    context: *mut c_void,
    layout: *const c_void,
    data: *const u32,
    words: usize,
    stride: usize,
    contains: u32,
    paths: PathHost,
    walk: unsafe extern "C" fn(*mut c_void, usize, usize, *mut c_void, ViewEmit) -> *mut c_void,
}

struct Records<'a> { ty: &'a Ty, words: &'a [u32] }
impl Records<'_> {
    fn borrow(&mut self, stride: usize) -> ViewRecords {
        ViewRecords { context: ptr::from_mut(self).cast(), layout: ptr::from_ref(self.ty).cast(), data: self.words.as_ptr(),
            words: self.words.len(), stride, contains: u32::from(self.ty.contains_views()), paths: path_host(), walk: Self::walk }
    }

    unsafe extern "C" fn walk(context: *mut c_void, base: usize, count: usize,
        output: *mut c_void, emit: ViewEmit) -> *mut c_void {
        let state = unsafe { &*context.cast::<Self>() };
        match state.ty.visit_view_fields(&state.words[base..base + count], |offset, _| unsafe { emit(output, offset) }) {
            Ok(()) => ptr::null_mut(),
            Err(failure) => unsafe { create_error(failure.as_ptr(), failure.len()) },
        }
    }
}

#[repr(C)]
pub(crate) struct DatasetBindingError { native: *mut c_void, source: *mut c_void }

impl DatasetBindingError {
    pub(crate) fn into_result(self) -> Result<()> {
        if !self.source.is_null() { return Err(unsafe { take_host_error(self.source) }); }
        unsafe { take_error(self.native) }
    }
}
#[repr(C)]
pub(crate) struct ViewName { bytes: *const u8, length: usize }
impl From<&str> for ViewName {
    fn from(name: &str) -> Self { Self { bytes: name.as_ptr(), length: name.len() } }
}
#[repr(C)]
struct ViewSource { element: *const c_void, identity: usize, error: *mut c_void }

#[repr(C)]
struct ViewBindingHost {
    context: *mut c_void,
    record: unsafe extern "C" fn(*const c_void, usize) -> usize,
    name: unsafe extern "C" fn(*const c_void, usize) -> ViewName,
    source: unsafe extern "C" fn(*mut c_void, usize) -> ViewSource,
    compatible: unsafe extern "C" fn(*const c_void, *const c_void) -> u32,
    publish: unsafe extern "C" fn(*mut c_void, *const usize, usize),
}

struct ViewBindings<'v, Source, F> {
    views: Vec<ViewBinding<'v, Source>>,
    source: F,
    sources: Vec<Source>,
}

impl<Source, F: for<'a> Fn(&'a Source) -> Result<(&'a Ty, usize)>> ViewBindings<'_, Source, F> {
    fn host(&mut self) -> ViewBindingHost {
        ViewBindingHost { context: ptr::from_mut(self).cast(), record: Self::record, name: Self::name,
            source: Self::source, compatible: Self::compatible, publish: Self::publish }
    }

    unsafe extern "C" fn record(context: *const c_void, index: usize) -> usize {
        unsafe { &*context.cast::<Self>() }.views[index].record as usize
    }

    unsafe extern "C" fn name(context: *const c_void, index: usize) -> ViewName {
        unsafe { &*context.cast::<Self>() }.views[index].field.into()
    }

    unsafe extern "C" fn source(context: *mut c_void, index: usize) -> ViewSource {
        let state = unsafe { &*context.cast::<Self>() };
        match (state.source)(&state.views[index].source) {
            Ok((ty, identity)) => ViewSource { element: ptr::from_ref(ty).cast(), identity, error: ptr::null_mut() },
            Err(error) => ViewSource { element: ptr::null(), identity: 0, error: store_host_error(error) },
        }
    }

    unsafe extern "C" fn compatible(expected: *const c_void, actual: *const c_void) -> u32 {
        let expected = unsafe { &*expected.cast::<Ty>() };
        let actual = unsafe { &*actual.cast::<Ty>() };
        u32::from(expected.same_layout(actual))
    }

    unsafe extern "C" fn publish(context: *mut c_void, selected: *const usize, count: usize) {
        let state = unsafe { &mut *context.cast::<Self>() };
        let mut selected = unsafe { std::slice::from_raw_parts(selected, count) }.iter().copied().peekable();
        state.sources = std::mem::take(&mut state.views).into_iter().enumerate()
            .filter_map(|(index, view)| selected.next_if_eq(&index).map(|_| view.source)).collect();
    }
}

unsafe extern "C" {
    #[link_name = "codec.type_layout::bind_dataset_views"]
    fn bind_dataset_views(records: ViewRecords, declared: usize, edges: ViewEdges, host: ViewBindingHost) -> DatasetBindingError;
    #[link_name = "codec.type_layout::require_unbound_dataset_views"]
    fn require_unbound_dataset_views(records: ViewRecords) -> *mut c_void;
    #[link_name = "codec.type_layout::dataset_view_source"]
    fn dataset_view_source(records: ViewRecords, count: u32, record: u32, name: ViewName, edges: ViewEdges) -> usize;
    #[link_name = "codec.type_layout::encode_dataset_views"]
    fn encode_dataset_views(edges: ViewEdges, base: usize, words: ViewWords, context: *mut c_void,
        header: unsafe extern "C" fn(*mut c_void, usize) -> ViewHeader) -> u32;
}
