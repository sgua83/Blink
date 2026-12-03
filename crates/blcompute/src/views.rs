//! 主机不可变存储持有真实子资源；CPU 物理地址只在绑定边界生成。
use crate::{Dataset, Result, error};
use blanguage::ir::Ty;
use std::{ffi::c_void, mem::MaybeUninit, ptr, sync::Arc};

#[derive(Clone)]
pub struct ReadDataset(Arc<Dataset>);
impl ReadDataset {
    /// Takes a dataset whose actual view graph has already been established.
    pub(crate) fn from_closed_graph(data: Dataset) -> Self {
        Self(Arc::new(data))
    }
    pub(crate) fn identity(&self) -> usize {
        Arc::as_ptr(&self.0) as usize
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
        &self.0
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
        if record >= self.count { return None; }
        let begin = record as usize * self.stride as usize;
        let words = &self.words[begin / 4..(begin + self.stride as usize).div_ceil(4)];
        let (offset, ty) = self.ty.field_at(field, words)?;
        ty.view.as_ref()?;
        let word = (begin + offset as usize) / 4;
        let source = unsafe { dataset_view_source(ViewEdges::borrow(&self.views.bindings), word) };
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
        let views = self.bind_views(views, |source| Ok((&source.0.ty, source.identity())))?;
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
        let stride = self.stride as usize / 4;
        let mut records = Records { ty: &self.ty, words: &self.words, failure: None };
        let mut input = ViewBindings {
            ty: &self.ty, words: &self.words, stride, views: &views, source,
            retained: Vec::new(), memory: Vec::new(), failure: None,
        };
        let mut bindings = Vec::<ViewEdge>::with_capacity(views.len());
        let edges = ViewEdges { data: bindings.as_mut_ptr(), count: views.len() };
        let host = input.host();
        let result = unsafe { bind_dataset_views(records.borrow(stride), self.count as usize, edges, host) };
        match result.status {
            ViewBindingStatus::Valid => {}
            ViewBindingStatus::Walk => return Err(error(records.failure.take().unwrap())),
            ViewBindingStatus::Count => return Err(error("view字段必须按各记录的实际活动载荷绑定真实不可变数据")),
            ViewBindingStatus::Record => return Err(error("view的记录范围与数据不一致")),
            ViewBindingStatus::Field => return Err(error(format!(
                "view字段{}不属于该记录的实际活动载荷", views[result.index].field
            ))),
            ViewBindingStatus::Source => return Err(input.failure.take().unwrap()),
            ViewBindingStatus::Type => return Err(error("view 的元素类型与绑定存储不一致")),
            ViewBindingStatus::Duplicate => return Err(error("view 字段重复绑定")),
            ViewBindingStatus::MissingEdge => panic!("view field has no active binding slot"),
            ViewBindingStatus::Stride => panic!("chunk size must be non-zero"),
        }
        unsafe { bindings.set_len(views.len()); }
        let mut keep = input.retained.into_iter().peekable();
        let sources = views.into_iter().enumerate().filter_map(|(index, view)| {
            if keep.next_if_eq(&index).is_some() { Some(view.source) } else { None }
        }).collect();
        Ok(Views { sources, bindings })
    }

    pub(crate) fn require_views(&self) -> Result<()> {
        if self.views.sources.is_empty() {
            require_unbound_views(&self.ty, self.stride, &self.words)?;
        }
        Ok(())
    }
}

pub(crate) fn require_unbound_views(ty: &Ty, stride: u32, words: &[u32]) -> Result<()> {
    let mut records = Records { ty, words, failure: None };
    match unsafe { require_unbound_dataset_views(records.borrow(stride as usize / 4)) } {
        ViewBindingStatus::Valid => Ok(()),
        ViewBindingStatus::Walk => Err(error(records.failure.take().unwrap())),
        ViewBindingStatus::Count => Err(error("CPU view数据缺少实际子资源所有权；原始字节不能代替with_views绑定")),
        ViewBindingStatus::Stride => panic!("chunk size must be non-zero"),
        _ => unreachable!("unexpected status from unbound view walk"),
    }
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
    words: usize,
    stride: usize,
    contains: u32,
    walk: unsafe extern "C" fn(*mut c_void, usize, usize, *mut c_void, ViewEmit) -> u32,
}

struct Records<'a> { ty: &'a Ty, words: &'a [u32], failure: Option<String> }
impl Records<'_> {
    fn borrow(&mut self, stride: usize) -> ViewRecords {
        ViewRecords { context: ptr::from_mut(self).cast(), words: self.words.len(), stride,
            contains: u32::from(self.ty.contains_views()), walk: Self::walk }
    }

    unsafe extern "C" fn walk(context: *mut c_void, base: usize, count: usize,
        output: *mut c_void, emit: ViewEmit) -> u32 {
        let state = unsafe { &mut *context.cast::<Self>() };
        match state.ty.visit_view_fields(&state.words[base..base + count], |offset, _| unsafe { emit(output, offset) }) {
            Ok(()) => 1,
            Err(failure) => { state.failure = Some(failure); 0 }
        }
    }
}

#[repr(u32)]
#[allow(dead_code)]
enum ViewBindingStatus { Valid, Walk, Count, Record, Field, Source, Type, Duplicate, MissingEdge, Stride }
#[repr(C)]
struct ViewBindingResult { status: ViewBindingStatus, index: usize }
#[repr(C)]
struct ViewField { element: *const c_void, offset: u32, found: u32 }
#[repr(C)]
struct ViewSource { element: *const c_void, identity: usize, found: u32 }

#[repr(C)]
struct ViewBindingHost {
    context: *mut c_void,
    record: unsafe extern "C" fn(*const c_void, usize) -> usize,
    field: unsafe extern "C" fn(*const c_void, usize, usize) -> ViewField,
    source: unsafe extern "C" fn(*mut c_void, usize) -> ViewSource,
    compatible: unsafe extern "C" fn(*const c_void, *const c_void) -> u32,
    allocate: unsafe extern "C" fn(*mut c_void, usize) -> *mut usize,
    retain: unsafe extern "C" fn(*mut c_void, usize),
}

struct ViewBindings<'a, 'v, Source, F> {
    ty: &'a Ty,
    words: &'a [u32],
    stride: usize,
    views: &'a [ViewBinding<'v, Source>],
    source: F,
    retained: Vec<usize>,
    memory: Vec<MaybeUninit<usize>>,
    failure: Option<Box<dyn std::error::Error + Send + Sync>>,
}

impl<Source, F: for<'a> Fn(&'a Source) -> Result<(&'a Ty, usize)>> ViewBindings<'_, '_, Source, F> {
    fn host(&mut self) -> ViewBindingHost {
        ViewBindingHost { context: ptr::from_mut(self).cast(), record: Self::record, field: Self::field,
            source: Self::source, compatible: Self::compatible, allocate: Self::allocate, retain: Self::retain }
    }

    unsafe extern "C" fn record(context: *const c_void, index: usize) -> usize {
        unsafe { &*context.cast::<Self>() }.views[index].record as usize
    }

    unsafe extern "C" fn field(context: *const c_void, index: usize, base: usize) -> ViewField {
        let state = unsafe { &*context.cast::<Self>() };
        let name = state.views[index].field;
        let Some((offset, ty)) = state.ty.field_at(name, &state.words[base..base + state.stride]) else {
            return ViewField { element: ptr::null(), offset: 0, found: 0 };
        };
        let element = ty.view.as_deref().map_or(ptr::null(), |value| ptr::from_ref(value).cast());
        ViewField { element, offset, found: 1 }
    }

    unsafe extern "C" fn source(context: *mut c_void, index: usize) -> ViewSource {
        let state = unsafe { &mut *context.cast::<Self>() };
        match (state.source)(&state.views[index].source) {
            Ok((ty, identity)) => ViewSource { element: ptr::from_ref(ty).cast(), identity, found: 1 },
            Err(failure) => {
                state.failure = Some(failure);
                ViewSource { element: ptr::null(), identity: 0, found: 0 }
            }
        }
    }

    unsafe extern "C" fn compatible(expected: *const c_void, actual: *const c_void) -> u32 {
        let expected = unsafe { &*expected.cast::<Ty>() };
        let actual = unsafe { &*actual.cast::<Ty>() };
        u32::from(expected.same_layout(actual))
    }

    unsafe extern "C" fn allocate(context: *mut c_void, words: usize) -> *mut usize {
        let state = unsafe { &mut *context.cast::<Self>() };
        state.memory.resize_with(words, MaybeUninit::uninit);
        state.memory.as_mut_ptr().cast()
    }

    unsafe extern "C" fn retain(context: *mut c_void, index: usize) {
        unsafe { &mut *context.cast::<Self>() }.retained.push(index);
    }
}

unsafe extern "C" {
    #[link_name = "codec.type_layout::bind_dataset_views"]
    fn bind_dataset_views(records: ViewRecords, declared: usize, edges: ViewEdges, host: ViewBindingHost) -> ViewBindingResult;
    #[link_name = "codec.type_layout::require_unbound_dataset_views"]
    fn require_unbound_dataset_views(records: ViewRecords) -> ViewBindingStatus;
    #[link_name = "codec.type_layout::dataset_view_source"]
    fn dataset_view_source(edges: ViewEdges, word: usize) -> usize;
    #[link_name = "codec.type_layout::encode_dataset_views"]
    fn encode_dataset_views(edges: ViewEdges, base: usize, words: ViewWords, context: *mut c_void,
        header: unsafe extern "C" fn(*mut c_void, usize) -> ViewHeader) -> u32;
}
