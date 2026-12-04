pub use crate::texture::{TextureInput, CpuTextureBinding, CpuTextures};
mod dataset;
mod image;
use image::{Allocation, LoadedCode};
use crate::{Dataset, DomainBindings, ReadDataset, Result, Value, arguments, error};
use crate::bindings::{self, DomainRelations, StorageSlots};
use crate::application::{FrameArguments, ResidentData};
use blanguage::{
    ExecutableProgram, TemplateProgram,
    ir::{CollectiveOperator, ExecutionPlan as Program, Ty},
    native::{BufferAddress, RangeResult, SortCode},
};
pub use dataset::CpuDataset;
use std::{ffi::c_void, sync::Arc};

type NativeRangeEntry =
    unsafe extern "C" fn(*const BufferAddress, *const u32, u64, u64, *mut u32) -> *mut c_void;

struct RangeWork<'a> {
    frame: Option<(&'a Arc<crate::application::Definitions>, usize, usize, &'a [CpuBuffer<'a>], Option<&'a Arc<Vec<crate::DomainRelation>>>)>,
    entry: *mut c_void,
    buffers: *const BufferAddress,
    // 范围摘要替换数据集后的私有槽；普通 map 的完整表在其后还可包含纹理。
    range_parameter_slot: usize,
    uniforms: *const u32,
    plan: RangePlan,
    result: RangeResult,
    partials: *mut u32,
    range_parameters: *const u32,
    range_parameter_words: usize,
    stage: usize,
}
#[derive(Clone, Copy)]
#[repr(C)]
struct RangePlan {
    count: usize,
    grain: usize,
    ranges: usize,
    submissions: usize,
}

#[repr(C)]
struct RangeInput {
    plan: RangePlan,
    entry: NativeRangeEntry,
    buffers: *const BufferAddress,
    parameter_slot: usize,
    uniforms: *const u32,
    frame_words: usize,
    partials: *mut u32,
    result_words: usize,
    errors: *mut *mut c_void,
    parameters: *const u32,
    parameter_words: usize,
    context: RangeContext,
}

#[repr(C)]
struct RangeRunResult {
    error: *mut c_void,
    system: u32,
    failed: u32,
}

impl RangeRunResult {
    fn into_error(self) -> Result<*mut c_void> {
        if self.failed == 0 {
            Ok(self.error)
        } else {
            Err(std::io::Error::from_raw_os_error(self.system as i32).into())
        }
    }
}

#[repr(C)]
struct RangeErrorOwner {
    join: unsafe extern "C" fn(*mut c_void, *mut c_void) -> *mut c_void,
    release: unsafe extern "C" fn(*mut c_void),
}

const RANGE_ERROR_OWNER: RangeErrorOwner = RangeErrorOwner {
    join: crate::application::blink_error_join,
    release: crate::application::blink_error_destroy,
};

#[repr(C)]
struct BufferReplacement {
    index: usize,
    slot: BufferAddress,
}

#[repr(C)]
struct SerialRangeBindings {
    buffers: *mut BufferAddress,
    replacements: *mut BufferReplacement,
    count: usize,
    uniforms: *mut u32,
}

#[repr(C)]
struct NativeThreadSample {
    kernel: u64,
    user: u64,
    error: u32,
    available: u32,
}

#[repr(C)]
struct NativeClockSample {
    ticks: i64,
    thread: NativeThreadSample,
}

#[repr(C)]
struct NativeRangeSample {
    result: *mut c_void,
    thread_id: u32,
    started: NativeClockSample,
    finished: NativeClockSample,
}

#[derive(Clone, Copy, Debug)]
pub struct CpuThreadTime {
    pub kernel_100ns: u64,
    pub user_100ns: u64,
}

#[derive(Clone, Copy, Debug)]
pub struct CpuTimePoint {
    pub qpc_ticks: i64,
    /// Cumulative worker CPU time or the original Windows query error.
    pub thread_time: std::result::Result<CpuThreadTime, u32>,
}

impl From<NativeClockSample> for CpuTimePoint {
    fn from(sample: NativeClockSample) -> Self {
        let thread = sample.thread;
        let thread_time = if thread.available == 0 {
            Err(thread.error)
        } else {
            Ok(CpuThreadTime { kernel_100ns: thread.kernel, user_100ns: thread.user })
        };
        Self { qpc_ticks: sample.ticks, thread_time }
    }
}

#[derive(Clone, Copy, Debug)]
pub struct CpuRangeTiming {
    pub begin: u32,
    pub end: u32,
    pub thread_id: u32,
    pub failed: bool,
    pub started: CpuTimePoint,
    pub finished: CpuTimePoint,
}

pub struct CpuRangeCall {
    /// The stage index in the original execution plan.
    pub stage: usize,
    /// The actual loaded entry at the time of the call.
    pub entry: usize,
    pub ranges: Vec<CpuRangeTiming>,
}

pub struct CpuRangeTimings {
    pub ticks_per_second: i64,
    pub calls: Vec<CpuRangeCall>,
}

impl CpuRangeTimings {
    pub fn new() -> Self {
        let ticks_per_second = unsafe { cpu_range_timer_frequency() };
        Self { ticks_per_second, calls: Vec::new() }
    }
}

/// A successful invocation writes all requested slots before returning.
unsafe fn capture_ranges<T>(
    timings: &mut Option<&mut CpuRangeTimings>,
    stage: usize,
    entry: usize,
    count: usize,
    run: impl FnOnce(Option<*mut CpuRangeTiming>) -> Result<T>,
) -> Result<T> {
    let Some(timings) = timings.as_deref_mut().filter(|_| count != 0) else {
        return run(None);
    };
    let mut call = reserve_range_call(timings, stage, entry, count)?;
    let result = run(Some(call.ranges.as_mut_ptr()))?;
    unsafe { publish_range_call(timings, call, count) };
    Ok(result)
}

fn reserve_range_call(
    timings: &mut CpuRangeTimings, stage: usize, entry: usize, count: usize,
) -> Result<CpuRangeCall> {
    timings.calls.try_reserve(1)?;
    let mut ranges = Vec::new();
    ranges.try_reserve_exact(count)?;
    Ok(CpuRangeCall { stage, entry, ranges })
}

/// The completed invocation initialized all recorded ranges.
unsafe fn publish_range_call(timings: &mut CpuRangeTimings, mut call: CpuRangeCall, count: usize) {
    unsafe { call.ranges.set_len(count) };
    timings.calls.push(call);
}

#[repr(C)]
struct RangeCall {
    entry: NativeRangeEntry,
    buffers: *const BufferAddress,
    uniforms: *mut u32,
    begin: u32,
    end: u32,
    output: *mut u32,
}

#[repr(C)]
struct RangeInvocation {
    call: RangeCall,
    frame_offset: usize,
    timing: *mut CpuRangeTiming,
    publish: unsafe extern "C" fn(*mut CpuRangeTiming, NativeRangeSample, u32, u32),
}

type WithRangeFrame = unsafe extern "C" fn(*const c_void, RangeInvocation) -> *mut c_void;

#[repr(C)]
struct RangeContext {
    frame: *const c_void,
    frame_offset: usize,
    with_frame: Option<WithRangeFrame>,
    timings: *mut CpuRangeTiming,
    timing_stride: usize,
    publish: unsafe extern "C" fn(*mut CpuRangeTiming, NativeRangeSample, u32, u32),
}

unsafe extern "C" {
    #[link_name = "blink.windows.time::cpu_range_timer_frequency"]
    fn cpu_range_timer_frequency() -> i64;
    #[link_name = "blink.windows.work::plan_ranges"]
    fn plan_ranges(count: u32, workers: u32, width: u32) -> RangePlan;
    #[link_name = "blink.windows.work::run_and_collect_ranges"]
    fn run_and_collect_ranges(input: RangeInput, owner: RangeErrorOwner) -> RangeRunResult;
    #[link_name = "blink.windows.work::run_serial_range"]
    fn run_serial_range(bindings: SerialRangeBindings, context: RangeContext, entry: NativeRangeEntry,
        end: u32, output: *mut u32) -> *mut c_void;
    #[link_name = "blink.windows.work::invoke_range_with_frame"]
    fn invoke_range_with_frame(invocation: RangeInvocation, frame: *mut c_void) -> *mut c_void;
}

fn plan_work(count: u32, workers: usize, width: u32) -> RangePlan {
    // The OS reports a positive count of logical processors within its u32 ABI.
    unsafe { plan_ranges(count, workers as u32, width) }
}

unsafe extern "C" fn publish_range_sample(
    timing: *mut CpuRangeTiming, sample: NativeRangeSample, begin: u32, end: u32,
) {
    unsafe { timing.write(CpuRangeTiming {
        begin, end, thread_id: sample.thread_id, failed: !sample.result.is_null(),
        started: sample.started.into(), finished: sample.finished.into(),
    }) };
}

unsafe extern "C" fn with_range_frame(context: *const c_void, invocation: RangeInvocation) -> *mut c_void {
    let work = unsafe { &*context.cast::<RangeWork<'_>>() };
    let (definitions, _, _, inputs, input_domains) = work.frame.unwrap();
    let mut frame = unsafe { crate::application::Frame::from_definitions(definitions.clone(), inputs, input_domains) };
    unsafe { invoke_range_with_frame(invocation, std::ptr::from_mut(&mut frame).cast()) }
}

impl RangeWork<'_> {
    fn context(&self, timing: Option<*mut CpuRangeTiming>) -> RangeContext {
        let (frame_offset, with_frame) = self.frame.map_or((0, None), |(_, offset, words, _, _)| {
            assert!(offset + 2 <= words);
            (offset, Some(with_range_frame as WithRangeFrame))
        });
        RangeContext {
            frame: std::ptr::from_ref(self).cast(), frame_offset, with_frame,
            timings: timing.unwrap_or(std::ptr::null_mut()), timing_stride: size_of::<CpuRangeTiming>(),
            publish: publish_range_sample,
        }
    }

    unsafe fn run(&self, errors: *mut *mut c_void, timing: Option<*mut CpuRangeTiming>) -> Result<*mut c_void> {
        let entry = unsafe { std::mem::transmute::<*mut c_void, NativeRangeEntry>(self.entry) };
        let completion = unsafe { run_and_collect_ranges(RangeInput {
            plan: self.plan, entry, buffers: self.buffers, parameter_slot: self.range_parameter_slot,
            uniforms: self.uniforms, frame_words: self.frame.map_or(0, |(_, _, words, _, _)| words),
            partials: self.partials, result_words: self.result.words(), errors,
            parameters: self.range_parameters, parameter_words: self.range_parameter_words,
            context: self.context(timing),
        }, RANGE_ERROR_OWNER) };
        completion.into_error()
    }

    unsafe fn invoke_serial(
        &self, address: *mut c_void, buffers: &mut [BufferAddress], replacements: &mut [BufferReplacement],
        uniforms: &mut [u32], end: u32, output: *mut u32, timings: &mut Option<&mut CpuRangeTimings>,
    ) -> Result<*mut c_void> {
        if let Some((_, offset, _, _, _)) = self.frame {
            assert!(offset + 2 <= uniforms.len());
        }
        let entry = unsafe { std::mem::transmute::<*mut c_void, NativeRangeEntry>(address) };
        let bindings = SerialRangeBindings {
            buffers: buffers.as_mut_ptr(), replacements: replacements.as_mut_ptr(),
            count: replacements.len(), uniforms: uniforms.as_mut_ptr(),
        };
        unsafe { capture_ranges(timings, self.stage, address as usize, 1,
            |timing| Ok(run_serial_range(bindings, self.context(timing), entry, end, output))) }
    }
}

/// 原CPU代码入口的当前Windows VM区段快照；不持有代码或授予地址访问权。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct CpuCodeMemory {
    /// 同一ExecutionPlan中的阶段索引；一个阶段可以包含多个原生代码入口。
    pub stage: usize,
    pub entry_address: usize,
    /// 所属执行程序是否持有代码分配。外部已链接模块的代码为false。
    pub runtime_owned: bool,
    pub allocation_address: usize,
    pub region_address: usize,
    /// VirtualQuery从入口所在页返回的区段跨度，不是单函数机器码长度。
    pub region_bytes: usize,
    /// Windows原始AllocationProtect、Protect、State及Type值。
    pub allocation_protection: u32,
    pub protection: u32,
    pub state: u32,
    pub kind: u32,
}
fn write_stdout(text: &[u8]) -> u32 {
    use std::io::Write;
    match std::io::stdout().lock().write(text) {
        Ok(n) => u32::from(n == text.len()),
        Err(_) => 0,
    }
}
fn print_line(value: impl std::fmt::Display) -> u32 {
    write_stdout(format!("{value}\n").as_bytes())
}
extern "C" fn print_u32(value: u32) -> u32 {
    print_line(value)
}
extern "C" fn print_i32(value: i32) -> u32 {
    print_line(value)
}
extern "C" fn print_u64(value: u64) -> u32 {
    print_line(value)
}
extern "C" fn print_i64(value: i64) -> u32 {
    print_line(value)
}
extern "C" fn print_bool(value: u32) -> u32 {
    print_line(value != 0)
}
#[link(name = "ucrt")]
unsafe extern "C" {
    fn _create_locale(category: i32, locale: *const std::ffi::c_char) -> *mut c_void;
    fn _free_locale(locale: *mut c_void);
    fn __stdio_common_vsprintf(
        options: u64,
        buffer: *mut std::ffi::c_char,
        count: usize,
        format: *const std::ffi::c_char,
        locale: *mut c_void,
        arguments: *const c_void,
    ) -> i32;
}
// 与独立 PE 使用同一 UCRT 格式及 C 数值区域，不改变宿主的当前区域设置。
extern "C" fn print_float(bits: u64, width: u32) -> u32 {
    let (value, format) = if width == 64 {
        (f64::from_bits(bits), c"%.17g\n")
    } else {
        (f32::from_bits(bits as u32) as f64, c"%.9g\n")
    };
    let mut text = [0u8; 32];
    let count = unsafe {
        let locale = _create_locale(4, c"C".as_ptr());
        if locale.is_null() {
            return 0;
        }
        let count = __stdio_common_vsprintf(
            2,
            text.as_mut_ptr().cast(),
            text.len(),
            format.as_ptr(),
            locale,
            (&value as *const f64).cast(),
        );
        _free_locale(locale);
        count
    };
    if count < 0 {
        return 0;
    }
    write_stdout(&text[..count as usize])
}
enum Continuation {
    Apply(*mut c_void),
    Scan {
        prefix: *mut c_void,
        apply: *mut c_void,
        source: usize,
        target: usize,
    },
}
#[repr(C)]
#[derive(Clone, Copy)]
struct SummaryRows {
    data: *mut c_void,
    count: usize,
    stride: usize,
}

#[repr(C)]
struct SummaryComponent {
    scalar: u32,
    offset: u32,
}

#[repr(C)]
struct SummaryType<'a> {
    layout: *const c_void,
    components: usize,
    bytes: u32,
    component: unsafe extern "C" fn(*const c_void, usize) -> SummaryComponent,
    borrow: std::marker::PhantomData<&'a Ty>,
}

impl<'a> SummaryType<'a> {
    fn new(layout: &'a Ty) -> Self {
        Self { layout: std::ptr::from_ref(layout).cast(), components: layout.components.len(),
            bytes: layout.size, component: summary_component, borrow: std::marker::PhantomData }
    }
}

unsafe extern "C" fn summary_component(layout: *const c_void, index: usize) -> SummaryComponent {
    let layout = unsafe { &*layout.cast::<Ty>() };
    let (scalar, offset) = layout.components[index];
    SummaryComponent { scalar: scalar as u32, offset }
}

#[repr(C)]
struct SortImage {
    source: usize,
    target: usize,
    initializers: *const *mut c_void,
    keys: usize,
    histogram: *mut c_void,
    scatter: *mut c_void,
    gather: *mut c_void,
}

#[repr(C)]
struct SortTimingSlots {
    slots: *mut CpuRangeTiming,
    failed: u32,
}

#[repr(C)]
struct SortObservation {
    context: *mut c_void,
    stride: usize,
    reserve: unsafe extern "C" fn(*mut c_void, *mut c_void, usize) -> SortTimingSlots,
    complete: unsafe extern "C" fn(*mut c_void),
    publish: unsafe extern "C" fn(*mut CpuRangeTiming, NativeRangeSample, u32, u32),
}

struct SortTimingCapture<'a> {
    timings: &'a mut CpuRangeTimings,
    stage: usize,
    pending: Option<(CpuRangeCall, usize)>,
    failure: Option<Box<dyn std::error::Error + Send + Sync>>,
}

unsafe extern "C" fn reserve_sort_timings(context: *mut c_void, entry: *mut c_void, count: usize) -> SortTimingSlots {
    let capture = unsafe { &mut *context.cast::<SortTimingCapture<'_>>() };
    match reserve_range_call(capture.timings, capture.stage, entry as usize, count) {
        Ok(mut call) => {
            let slots = call.ranges.as_mut_ptr();
            capture.pending = Some((call, count));
            SortTimingSlots { slots, failed: 0 }
        }
        Err(error) => {
            capture.failure = Some(error);
            SortTimingSlots { slots: std::ptr::null_mut(), failed: 1 }
        }
    }
}

unsafe extern "C" fn complete_sort_timings(context: *mut c_void) {
    let capture = unsafe { &mut *context.cast::<SortTimingCapture<'_>>() };
    let (call, count) = capture.pending.take().expect("completed sort pass reserved its timings");
    unsafe { publish_range_call(capture.timings, call, count) };
}

unsafe extern "C" {
    #[link_name = "blink.windows.cpu_collective::reduce_summary"]
    fn reduce_summary(rows: SummaryRows, layout: SummaryType<'_>, operation: CollectiveOperator, output: *mut u8);
    #[link_name = "blink.windows.cpu_collective::scan_summary"]
    fn scan_summary(rows: SummaryRows, layout: SummaryType<'_>, operation: CollectiveOperator, segmented: u32);
    #[link_name = "blink.windows.cpu_collective::segmented_summary"]
    fn segmented_summary(rows: SummaryRows, layout: SummaryType<'_>, operation: CollectiveOperator,
        count: u32, output: *mut u8);
    #[link_name = "blink.windows.cpu_collective::compact_prefix"]
    fn compact_prefix(rows: SummaryRows, output: *mut u8);
    #[link_name = "blink.windows.cpu_sort::sort_records"]
    fn sort_records(image: SortImage, buffers: *const BufferAddress, count: u32, workers: u32,
        owner: RangeErrorOwner, observation: SortObservation) -> RangeRunResult;
}

fn run_sort(
    code: &SortCode<*mut c_void>, pointers: &[BufferAddress], count: u32, workers: u32,
    stage: usize, timings: Option<&mut CpuRangeTimings>,
) -> Result<()> {
    let image = SortImage {
        source: code.source, target: code.target, initializers: code.initialize.as_ptr(),
        keys: code.initialize.len(), histogram: code.histogram, scatter: code.scatter, gather: code.gather,
    };
    let mut capture = timings.map(|timings| SortTimingCapture { timings, stage, pending: None, failure: None });
    let context = capture.as_mut().map_or(std::ptr::null_mut(), |capture| std::ptr::from_mut(capture).cast());
    let observation = SortObservation {
        context, stride: size_of::<CpuRangeTiming>(), reserve: reserve_sort_timings,
        complete: complete_sort_timings, publish: publish_range_sample,
    };
    let result = unsafe { sort_records(image, pointers.as_ptr(), count, workers, RANGE_ERROR_OWNER, observation) };
    if let Some(error) = capture.and_then(|capture| capture.failure) {
        return Err(error);
    }
    unsafe { crate::application::take_error(result.into_error()?) }
}

enum StageCode {
    Element {
        main: *mut c_void,
        continuation: Option<Continuation>,
        result: RangeResult,
    },
    Sort(SortCode<*mut c_void>),
}
pub struct CpuProgram {
    code: CpuCode,
}
pub struct CpuTemplate {
    code: CpuCode,
}
struct CpuCode {
    program: Program,
    definitions: Option<std::sync::Arc<crate::application::Definitions>>,
    stages: Vec<StageCode>,
    workers: usize,
    // All addresses in this program borrow the same loaded code.
    allocation: Option<Arc<Allocation>>,
}
pub struct Bindings<D = Vec<Dataset>> {
    pub datasets: D,
    pub textures: Vec<TextureInput>,
}
/// 错误连同本次实际拥有组交回；数据及纹理只移动，已发生的CPU写入保持。
pub type OwnedRunResult = std::result::Result<
    DomainBindings<CpuDataset>,
    (Box<dyn std::error::Error + Send + Sync>, Bindings<DomainBindings<CpuDataset>>),
>;
impl<D: Into<CpuDataset>> From<Vec<D>> for Bindings<DomainBindings<CpuDataset>> {
    fn from(datasets: Vec<D>) -> Self {
        Self {
            datasets: datasets
                .into_iter()
                .map(Into::into)
                .collect::<Vec<_>>()
                .into(),
            textures: Vec::new(),
        }
    }
}
impl From<DomainBindings<Dataset>> for Bindings<DomainBindings<CpuDataset>> {
    fn from(datasets: DomainBindings<Dataset>) -> Self {
        Self {
            datasets: datasets.into(),
            textures: Vec::new(),
        }
    }
}
impl From<DomainBindings<CpuDataset>> for Bindings<DomainBindings<CpuDataset>> {
    fn from(datasets: DomainBindings<CpuDataset>) -> Self {
        Self {
            datasets,
            textures: Vec::new(),
        }
    }
}
impl From<Bindings<DomainBindings<Dataset>>> for Bindings<DomainBindings<CpuDataset>> {
    fn from(bindings: Bindings<DomainBindings<Dataset>>) -> Self {
        Self {
            datasets: bindings.datasets.into(),
            textures: bindings.textures,
        }
    }
}
impl<D: Into<CpuDataset>> From<Bindings<Vec<D>>> for Bindings<DomainBindings<CpuDataset>> {
    fn from(bindings: Bindings<Vec<D>>) -> Self {
        Self {
            datasets: bindings
                .datasets
                .into_iter()
                .map(Into::into)
                .collect::<Vec<_>>()
                .into(),
            textures: bindings.textures,
        }
    }
}
impl CpuProgram {
    /// 只读查询原代码入口的当前VM区段和原拥有关系；结果不延长代码寿命。
    /// 外部模块的多个入口可能共用区段，不能逐入口累加为独占分配。
    pub fn code_memory(&self) -> Result<Vec<CpuCodeMemory>> {
        self.code.code_memory()
    }
    /// 借用实际执行程序的唯一数据布局，供原生消费者创建绑定。
    pub fn program(&self) -> &Program {
        &self.code.program
    }
    #[cfg(feature="compiler")]
    pub fn new(program: ExecutableProgram) -> Result<Self> {
        Self::from_image(blanguage::native::compile_program(program).map_err(error)?)
    }
    pub fn from_image(image: blanguage::native::ProgramImage<ExecutableProgram>) -> Result<Self> {
        Ok(Self {
            code: CpuCode::raw(image).map_err(|(error, _)| error)?,
        })
    }
    /// 借用所属原生模块的已链接代码；执行布局仍由同一编译产物交接。
    ///
    /// # Safety
    /// 映像必须来自同一无前置条件入口的编译产物。每个地址都必须具有对应范围ABI；
    /// 所属模块及其依赖须保持到最后真实CPU工作和本程序消费者结束。
    #[doc(hidden)]
    pub unsafe fn from_linked(image: blanguage::native::ProgramImage<ExecutableProgram, *const u8>) -> Result<Self> {
        Ok(Self { code: CpuCode::linked(image).map_err(|(error, _)| error)? })
    }
    /// 绑定同次静态链接的范围代码与唯一模块工厂目录，不创建中间Frame或代码VM。
    ///
    /// # Safety
    /// image的目录已交给factories而不再嵌入映像；工厂顺序对应静态基址，
    /// 所有代码与资源合同来自同次可信产物，模块及依赖保持到最后消费者结束。
    #[doc(hidden)]
    pub unsafe fn from_linked_modules(
        image: blanguage::native::ProgramImage<ExecutableProgram, *const u8>,
        factories: &[blanguage::resource::ModuleFactory],
    ) -> Result<Self> {
        unsafe { Self::bind_linked_root(image, |address| *address, factories) }
    }

    /// The image, entry addresses and optional factory table come from the same trusted link.
    pub(crate) unsafe fn from_linked_indices(
        image: blanguage::native::ProgramImage<ExecutableProgram, usize>,
        entries: &[*const u8],
        factories: Option<&[blanguage::resource::ModuleFactory]>,
    ) -> Result<Self> {
        if let Some(factories) = factories {
            return unsafe { Self::bind_linked_root(image, |index| entries[*index], factories) };
        }
        let workers = std::thread::available_parallelism()?.get();
        Ok(Self { code: CpuCode::bind_indices(image, workers, entries, None) })
    }

    unsafe fn bind_linked_root<C>(
        image: blanguage::native::ProgramImage<ExecutableProgram, C>,
        entry: impl FnMut(&C) -> *const u8,
        factories: &[blanguage::resource::ModuleFactory],
    ) -> Result<Self> {
        let workers = std::thread::available_parallelism()?.get();
        let stages = CpuCode::load_linked_stages(image.stages(), entry);
        let (program, _, _, _) = image.into_parts();
        let definitions = unsafe {
            crate::application::Definitions::linked(factories, |image, code| {
                Ok(CpuTemplate::from_linked_indices(image, code, workers))
            })
        }?;
        Ok(Self { code: CpuCode {
            program, stages, workers, definitions: Some(Arc::new(definitions)), allocation: None,
        } })
    }
    pub fn run(&self, datasets: &mut [Dataset], values: &[Value]) -> Result<()> {
        self.code.run(datasets, &[], values)
    }
    pub fn run_owned(
        &self,
        bindings: impl Into<Bindings<DomainBindings<CpuDataset>>>,
        values: &[Value],
    ) -> OwnedRunResult {
        self.code.run_owned(bindings.into(), values, None)
    }

    /// Execute the original owned run and append the native calls actually made.
    pub fn run_owned_observed(
        &self,
        bindings: impl Into<Bindings<DomainBindings<CpuDataset>>>,
        values: &[Value],
        timings: &mut CpuRangeTimings,
    ) -> OwnedRunResult {
        self.code.run_owned(bindings.into(), values, Some(timings))
    }
}
impl CpuTemplate {
    /// 只读查询原代码入口的当前VM区段和原拥有关系；结果不延长代码寿命。
    /// 外部模块的多个入口可能共用区段，不能逐入口累加为独占分配。
    pub fn code_memory(&self) -> Result<Vec<CpuCodeMemory>> {
        self.code.code_memory()
    }
    pub fn program(&self) -> &Program {
        &self.code.program
    }
    #[cfg(feature="compiler")]
    pub fn new(program: TemplateProgram) -> Result<Self> {
        Self::from_image(blanguage::native::compile_program(program).map_err(error)?)
            .map_err(|(error, _)| error)
    }
    /// 借用所属原生模块的已链接条件范围，失败交回同一未改映像。
    ///
    /// # Safety
    /// 映像及地址必须来自同一TemplateProgram编译产物并满足原范围ABI；
    /// 所属模块与依赖保持到最后CPU工作和程序消费者结束，原前缀前提由实际调用交接。
    #[doc(hidden)]
    pub unsafe fn from_linked(image: blanguage::native::ProgramImage<TemplateProgram, *const u8>) -> std::result::Result<Self, (Box<dyn std::error::Error + Send + Sync>, blanguage::native::ProgramImage<TemplateProgram, *const u8>)> {
        CpuCode::linked(image).map(|code| Self { code })
    }
    /// The template and entry table belong to the same linked module.
    pub(crate) unsafe fn from_linked_indices(
        image: blanguage::native::ProgramImage<TemplateProgram, usize>,
        entries: &[*const u8],
        workers: usize,
    ) -> Self {
        Self { code: CpuCode::bind_indices(image, workers, entries, None) }
    }
    /// 装入失败交回原错误和同一未改映像；本调用没有执行数据。
    pub fn from_image(image: blanguage::native::ProgramImage<TemplateProgram>) -> std::result::Result<Self, (Box<dyn std::error::Error + Send + Sync>, blanguage::native::ProgramImage<TemplateProgram>)> {
        CpuCode::raw(image).map(|code| Self { code })
    }
    pub fn run(
        &self,
        bindings: impl Into<Bindings<DomainBindings<CpuDataset>>>,
        values: &[Value],
    ) -> OwnedRunResult {
        self.code.run_owned(bindings.into(), values, None)
    }

    /// Execute the original template and append the native calls actually made.
    pub fn run_observed(
        &self,
        bindings: impl Into<Bindings<DomainBindings<CpuDataset>>>,
        values: &[Value],
        timings: &mut CpuRangeTimings,
    ) -> OwnedRunResult {
        self.code.run_owned(bindings.into(), values, Some(timings))
    }

    pub(crate) fn run_projected(
        &self,
        datasets: &mut [&mut ResidentData],
        domains: &mut DomainRelations,
        arguments: &FrameArguments<'_>,
        textures: &[CpuTextureBinding<'_>],
        uniforms: Vec<u32>,
        definitions: &std::sync::Arc<crate::application::Definitions>,
    ) -> Result<()> {
        self.code.run_mapped(datasets, domains, textures, uniforms,
            StorageSlots::Frame(arguments), Some(definitions), None)
    }
}
#[derive(Clone, Copy)]
pub(crate) struct CpuBuffer<'a> {
    pub(crate) ty: &'a Ty,
    pub(crate) stride: u32,
    pub(crate) count: u32,
    pub(crate) pointer: *mut u32,
    pub(crate) writable: bool,
}
impl<'a> CpuBuffer<'a> {
    fn require_layout(data: &Dataset) -> Result<()> {
        if data.stride != blanguage::ir::align_up(data.ty.size, data.ty.align) {
            return Err(error("原生CPU绑定的物理记录布局与其类型不一致"));
        }
        Ok(())
    }
    fn owned(data: &'a mut Dataset) -> Result<Self> {
        Self::require_layout(data)?;
        data.require_views()?;
        Ok(Self {
            ty: &data.ty,
            stride: data.stride,
            count: data.count,
            pointer: data.words.as_mut_ptr(),
            writable:true,
        })
    }
    fn read(data: &'a ReadDataset) -> Result<Self> {
        Self::require_layout(data)?;
        Ok(Self {
            ty: &data.ty,
            stride: data.stride,
            count: data.count,
            pointer: data.words.as_ptr().cast_mut(),
            writable:false,
        })
    }
}
trait CpuStorage:crate::DomainStorage {
    fn cpu_metadata(&self)->(&Ty,u32,bool);
    fn cpu_buffer(&mut self)->Result<CpuBuffer<'_>>;
}
impl CpuStorage for CpuDataset {
    fn cpu_metadata(&self)->(&Ty,u32,bool){(&self.ty,self.count,!matches!(self,CpuDataset::Read(_)))}
    fn cpu_buffer(&mut self)->Result<CpuBuffer<'_>>{match self {Self::Owned(data)=>CpuBuffer::owned(data),Self::Read(data)=>CpuBuffer::read(data)}}
}
impl CpuStorage for &mut ResidentData {
    fn cpu_metadata(&self)->(&Ty,u32,bool){match &**self {
        ResidentData::Cpu(data)=>data.cpu_metadata(),
        ResidentData::CpuBorrow(data)=>(data.layout(),data.count,data.writable),
        ResidentData::Gpu(data)=>(data.layout(),data.count(),false),
    }}
    fn cpu_buffer(&mut self)->Result<CpuBuffer<'_>>{match &mut **self {
        ResidentData::Cpu(data)=>data.cpu_buffer(),
        ResidentData::CpuBorrow(data)=>Ok(CpuBuffer{ty:data.layout(),stride:data.stride,count:data.count,pointer:data.pointer,writable:data.writable}),
        ResidentData::Gpu(_)=>Err(error("CPU 访问需要先显式 download 数据")),
    }}
}
impl CpuCode {
    fn code_memory(&self) -> Result<Vec<CpuCodeMemory>> {
        let mut result = Vec::new();
        let runtime_owned = self.allocation.is_some();
        let mut add = |stage, address| -> Result<()> {
            result.push(image::query(stage, address, runtime_owned)?);
            Ok(())
        };
        for (stage, code) in self.stages.iter().enumerate() {
            match code {
                StageCode::Element { main, continuation, .. } => {
                    add(stage, *main)?;
                    match continuation {
                        Some(Continuation::Apply(code)) => add(stage, *code)?,
                        Some(Continuation::Scan { prefix, apply, .. }) => {
                            add(stage, *prefix)?;
                            add(stage, *apply)?;
                        }
                        None => {}
                    }
                }
                StageCode::Sort(code) => {
                    for address in code.initialize.iter().copied().chain([code.histogram, code.scatter, code.gather]) {
                        add(stage, address)?;
                    }
                }
            }
        }
        Ok(result)
    }
    fn raw<P>(image: blanguage::native::ProgramImage<P>) -> std::result::Result<Self, (Box<dyn std::error::Error + Send + Sync>, blanguage::native::ProgramImage<P>)> {
        let workers=match std::thread::available_parallelism(){Ok(workers)=>workers.get(),Err(error)=>return Err((error.into(),image))};
        let (loaded, definitions) = match image::load(&image, workers) {
            Ok(code) => code,
            Err(error) => return Err((error, image)),
        };
        let mut remaining = loaded.as_ref().map_or(&[][..], LoadedCode::entries);
        let allocation = loaded.as_ref().map(|loaded| &loaded.allocation);
        Ok(Self::from_image(image, workers, &mut |stages, functions| {
            let stages = Self::load_stages(stages, &mut |_| {
                let (row, rest) = remaining.split_first().unwrap();
                remaining = rest;
                unsafe { loaded.as_ref().unwrap().base.add(row.begin as usize) }.cast()
            });
            // These entries were already placed and resolved by the native image loader.
            remaining = &remaining[functions..];
            stages
        }, definitions, allocation))
    }
    fn linked<P>(image: blanguage::native::ProgramImage<P, *const u8>) -> std::result::Result<Self, (Box<dyn std::error::Error + Send + Sync>, blanguage::native::ProgramImage<P, *const u8>)> {
        let workers=match std::thread::available_parallelism(){Ok(workers)=>workers.get(),Err(error)=>return Err((error.into(),image))};
        Ok(Self::from_image(image, workers, &mut |stages, _| {
            Self::load_linked_stages(stages, |address| *address)
        }, None, None))
    }
    fn bind_indices<P>(
        image: blanguage::native::ProgramImage<P, usize>, workers: usize,
        entries: &[*const u8], allocation: Option<&Arc<Allocation>>,
    ) -> Self {
        Self::from_image(image, workers, &mut |stages, _| {
            Self::load_linked_stages(stages, |index| entries[*index])
        }, None, allocation)
    }
    fn from_image<P, C>(
        image: blanguage::native::ProgramImage<P, C>, workers: usize,
        load: &mut impl FnMut(&[blanguage::native::StageCode<C>], usize) -> Vec<StageCode>,
        linked: Option<crate::application::Definitions>,
        allocation: Option<&Arc<Allocation>>,
    ) -> Self {
        use blanguage::resource::Image;
        use crate::application::{Definitions, ProgramSlot};

        let stages = load(image.stages(), image.functions().len());
        let (program, _, _, resources) = image.into_parts();
        let definitions = match resources {
            Some(module) => {
                let programs = module.images.into_iter().map(|image| match image {
                    Image::Cpu(image) => ProgramSlot::Cpu(CpuTemplate {
                        code: Self::from_image(image, workers, load, None, allocation),
                    }),
                    Image::Gpu(image) => ProgramSlot::Gpu(std::sync::Arc::new(image)),
                });
                Some(match linked {
                    Some(mut definitions) => {
                        // Linked module indices start after the root's types and programs.
                        drop(definitions.types.splice(0..0, module.types));
                        drop(definitions.programs.splice(0..0, programs));
                        definitions
                    }
                    None => Definitions { types: module.types, programs: programs.collect() },
                })
            }
            None => linked,
        }.map(std::sync::Arc::new);
        let allocation = allocation.filter(|_| !stages.is_empty()).cloned();
        Self { program, stages, workers, definitions, allocation }
    }
    fn load_linked_stages<C>(
        stages: &[blanguage::native::StageCode<C>],
        mut entry: impl FnMut(&C) -> *const u8,
    ) -> Vec<StageCode> {
        Self::load_stages(stages, &mut |code| entry(code).cast_mut().cast())
    }
    fn load_stages<C>(stages: &[blanguage::native::StageCode<C>], load: &mut impl FnMut(&C) -> *mut c_void) -> Vec<StageCode> {
        use blanguage::native::{ContinuationCode,StageCode as ImageStage};
        stages.iter().map(|image|match image{
            ImageStage::Sort(code)=>StageCode::Sort(SortCode {
                source: code.source, target: code.target,
                initialize: code.initialize.iter().map(&mut *load).collect(),
                histogram: load(&code.histogram), scatter: load(&code.scatter), gather: load(&code.gather),
            }),
            ImageStage::Element{main,continuation,result}=>StageCode::Element{
                main:load(main),
                continuation:continuation.as_ref().map(|continuation|match continuation{
                    ContinuationCode::ReductionTail(code)|ContinuationCode::ScanAdd(code)
                    |ContinuationCode::CompactScatter(code)|ContinuationCode::SegmentedFinish(code)=>Continuation::Apply(load(code)),
                    ContinuationCode::Scan{prefix,apply,source,target}=>Continuation::Scan{
                        prefix:load(prefix),apply:load(apply),source:*source,target:*target,
                    },
                }),
                result:*result,
            },
        }).collect()
    }
    fn run_owned(
        &self,
        mut bindings: Bindings<DomainBindings<CpuDataset>>,
        values: &[Value],
        timings: Option<&mut CpuRangeTimings>,
    ) -> OwnedRunResult {
        let uniforms = arguments(&self.program, bindings.datasets.datasets.iter().map(|data| {
            let (ty, count, _) = data.cpu_metadata();
            (ty, count, Some(0))
        }), values);
        let result = uniforms.and_then(|uniforms| {
            let descriptions = CpuTextures::new(&bindings.textures);
            let DomainBindings { datasets, domains } = &mut bindings.datasets;
            self.run_mapped(datasets, domains, &descriptions.bindings(), uniforms,
                StorageSlots::Direct, self.definitions.as_ref(), timings)
        });
        match result {
            Ok(()) => Ok(bindings.datasets),
            Err(error) => Err((error, bindings)),
        }
    }
    fn run_mapped<D:CpuStorage>(
        &self,
        datasets: &mut [D],
        domains: &mut DomainRelations,
        textures: &[CpuTextureBinding<'_>],
        uniforms: Vec<u32>,
        slots: StorageSlots<'_>,
        definitions:Option<&std::sync::Arc<crate::application::Definitions>>,
        timings: Option<&mut CpuRangeTimings>,
    ) -> Result<()> {
        bindings::require(|slot| datasets.get(slot), domains, &self.program, slots)?;
        let physical = |i| slots.location(i);
        let count = self.program.buffers().len();
        for (data, binding) in (0..count)
            .map(|i| &datasets[physical(i).0])
            .zip(self.program.buffers())
        {
            if !data.cpu_metadata().2 && binding.access != blanguage::ast::Access::Read
            {
                return Err(error("冻结的 CPU 存储只能绑定 read dataset"));
            }
        }
        let input_domains = if self.program.native_frame().is_some() {
            bindings::initial_frame_relations(datasets, domains, &self.program, slots)
        } else {
            Vec::new()
        };
        let mut buffers = Vec::with_capacity(count);
        for data in &mut *datasets {
            buffers.push(data.cpu_buffer()?);
        }
        // arguments已核对同一存储类型与偏移；这里只交接原指针描述符。
        let project = |buffers: &[CpuBuffer<'_>], i| {
            let (physical, offset) = physical(i);
            let expected = &self.program.buffers()[i];
            let buffer = buffers[physical];
            CpuBuffer {
                ty: &expected.ty,
                pointer: buffer.pointer.cast::<u8>().wrapping_add(offset as usize).cast(),
                writable: buffer.writable && expected.access != blanguage::ast::Access::Read,
                ..buffer
            }
        };
        let physical_count = buffers.len();
        for i in physical_count..count {
            buffers.push(project(&buffers, i));
        }
        // 物理槽按首次绑定分配，其索引不大于当前逻辑索引。逆序覆盖保留尚未消费的槽。
        for i in (0..physical_count).rev() {
            buffers[i] = project(&buffers, i);
        }
        let original = |i| slots.original(i);
        self.run_buffers(&buffers, textures, uniforms, || {
            bindings::invalidate(domains, &self.program.write_regions, slots);
        }, definitions, input_domains, timings)?;
        bindings::produce(domains, &self.program, original, |i| datasets[physical(i).0].element_count());
        Ok(())
    }
    fn run(
        &self,
        datasets: &mut [Dataset],
        textures: &[TextureInput],
        values: &[Value],
    ) -> Result<()> {
        let uniforms = arguments(&self.program, datasets.iter().map(|data| (&data.ty, data.count, None)), values)?;
        let buffers = datasets
            .iter_mut()
            .map(CpuBuffer::owned)
            .collect::<Result<Vec<_>>>()?;
        let descriptions = CpuTextures::new(textures);
        self.run_buffers(&buffers, &descriptions.bindings(), uniforms, || {}, self.definitions.as_ref(), Vec::new(), None)
    }
    fn run_buffers(
        &self,
        buffers: &[CpuBuffer<'_>],
        textures: &[CpuTextureBinding<'_>],
        mut uniforms: Vec<u32>,
        writing: impl FnOnce(),
        definitions:Option<&std::sync::Arc<crate::application::Definitions>>,
        input_domains: Vec<crate::DomainRelation>,
        mut timings: Option<&mut CpuRangeTimings>,
    ) -> Result<()> {
        if textures.len() != self.program.texture_count()
            || textures.iter().zip(self.program.textures().iter().flat_map(|binding|
                std::iter::repeat_n(binding, binding.elements() as usize)))
                .any(|(texture, binding)| texture.dimension() != binding.dimension()
                    || binding.format.is_some_and(|format| texture.format_code() != format as u32)) {
            return Err(error("纹理绑定数量、维度或格式与程序接口不一致"));
        }
        let frame=self.program.native_frame().map(|offset|
            definitions.map(|definitions|(definitions,offset as usize/4,uniforms.len(),buffers))
                .ok_or_else(||error("CPU范围映像缺少实际资源定义目录"))).transpose()?;
        let mut pointers: Vec<_> = buffers
            .iter()
            .map(|d| BufferAddress { address: d.pointer, stride: d.stride as usize })
            .chain(textures.iter().map(|texture| BufferAddress { address: texture.pointer(), stride: 0 }))
            .collect();
        // 原参数及投影已接受；取得可写访问时撤回旧计数关系。
        // 后续失败可能已有写入，不将未完成调用发布为完整保证。
        writing();
        let mut errors = Vec::new();
        // Only element entries can open a private frame. Keep its facts through the last such stage.
        let mut input_domains = frame.and_then(|_| {
            self.stages.iter().rposition(|code| matches!(code, StageCode::Element { .. }))
        }).map(|last_stage| (last_stage, DomainRelations::Owned(input_domains)));
        for (stage_index, (stage, code)) in self.program.stages().iter().zip(&self.stages).enumerate() {
            // Input projection has already applied the first stage's writes.
            if stage_index != 0 && let Some((_, domains)) = &mut input_domains {
                bindings::invalidate(domains, &stage.write_regions, StorageSlots::Direct);
            }
            let count = if let Some(prefix) = &stage.prefix {
                unsafe {
                    buffers[prefix.binding]
                        .pointer.cast::<u8>()
                        .add(prefix.word as usize).cast::<u32>()
                        .read()
                }
            } else {
                buffers[stage.domain].count
            };
            match code {
                StageCode::Sort(code) => run_sort(code, &pointers, count, self.workers as u32, stage_index,
                    timings.as_deref_mut())?,
                StageCode::Element { main, continuation, result } => {
                    let result = *result;
                    uniforms[0] = count;
                    let width = if stage.has_tile_scope() { stage.workgroup_width() } else { 1 };
                    let plan = plan_work(count, self.workers, width);
                    let range_count = plan.ranges;
                    let partial_words = range_count * result.words();
                    let mut storage = Vec::<u32>::new();
                    storage.try_reserve_exact(partial_words)?;
                    let partials = &mut storage.spare_capacity_mut()[..partial_words];
                    let mut ranges = RangeWork {
                        frame: frame.map(|(definitions, offset, words, inputs)| {
                            let facts = input_domains.as_mut().and_then(|(_, domains)| domains.share());
                            (definitions, offset, words, inputs, facts)
                        }),
                        entry: *main,
                        buffers: pointers.as_ptr(),
                        range_parameter_slot: self.program.buffers().len(),
                        uniforms: uniforms.as_ptr(),
                        plan,
                        result,
                        partials: partials.as_mut_ptr().cast(),
                        range_parameters: std::ptr::null(),
                        range_parameter_words: result.words(),
                        stage: stage_index,
                    };
                    // On success every range has written the fields and metadata consumed below.
                    self.execute(&mut ranges, &mut errors, &mut timings)?;
                    let summaries = SummaryRows {
                        data: partials.as_mut_ptr().cast(),
                        count: range_count,
                        stride: result.words() * size_of::<u32>(),
                    };
                    if let blanguage::ir::Operation::Reduce(reduction) = &stage.operation {
                        unsafe {
                            let output = buffers[reduction.fields.target].pointer.cast::<u8>()
                                .add(reduction.fields.target_word as usize);
                            reduce_summary(summaries, SummaryType::new(&reduction.ty), reduction.operator, output);
                        }
                    }
                    if let Some(continuation) = continuation {
                        let next = match continuation {
                            Continuation::Scan {
                                prefix,
                                apply,
                                source,
                                target,
                            } => {
                                let summary = BufferAddress { address: partials.as_mut_ptr().cast(), stride: result.words() * 4 };
                                let failure = unsafe {
                                    ranges.invoke_serial(
                                        *prefix,
                                        &mut pointers,
                                        &mut [BufferReplacement { index: *source, slot: summary },
                                            BufferReplacement { index: *target, slot: summary }],
                                        &mut uniforms,
                                        range_count as u32,
                                        std::ptr::null_mut(),
                                        &mut timings,
                                    )
                                }?;
                                unsafe { crate::application::take_error(failure) }?;
                                Some(apply)
                            }
                            Continuation::Apply(next) => {
                                if let blanguage::ir::Operation::CustomReduce(r) = &stage.operation {
                                    let k = r.ty.size.div_ceil(4) as usize;
                                    let summary = BufferAddress { address: partials.as_mut_ptr().cast(), stride: k * 4 };
                                    let failure = unsafe {
                                        // The tail writes the declared components only on its success path.
                                        let output = buffers[r.fields.target]
                                            .pointer
                                            .cast::<u8>()
                                            .add(r.fields.target_word as usize)
                                            .cast::<u32>();
                                        ranges.invoke_serial(
                                            *next,
                                            &mut pointers,
                                            &mut [BufferReplacement { index: r.fields.source, slot: summary }],
                                            &mut uniforms,
                                            range_count as u32,
                                            output,
                                            &mut timings,
                                        )
                                    }?;
                                    unsafe { crate::application::take_error(failure) }?;
                                    None
                                } else {
                                    if let blanguage::ir::Operation::SegmentedReduce(reduction) = &stage.operation {
                                        let values = &reduction.values;
                                        unsafe {
                                            let output = buffers[reduction.count.binding].pointer.cast::<u8>()
                                                .add(reduction.count.word as usize);
                                            segmented_summary(summaries, SummaryType::new(&values.ty), values.operator, count, output);
                                        }
                                    } else if let blanguage::ir::Operation::ScanExclusive(scan) = &stage.operation {
                                        unsafe { scan_summary(summaries, SummaryType::new(&scan.ty), scan.operator,
                                            u32::from(scan.head_word.is_some())) };
                                    } else {
                                        unsafe {
                                            let output = match &stage.operation {
                                                blanguage::ir::Operation::Compact(compaction) => buffers[compaction.count]
                                                    .pointer.cast::<u8>().add(compaction.count_word as usize),
                                                _ => std::ptr::null_mut(),
                                            };
                                            compact_prefix(summaries, output);
                                        }
                                    }
                                    Some(next)
                                }
                            }
                        };
                        if let Some(next) = next {
                            ranges.entry = *next;
                            ranges.buffers = pointers.as_ptr();
                            ranges.uniforms = uniforms.as_ptr();
                            ranges.result = RangeResult::None;
                            ranges.range_parameters = partials.as_ptr().cast();
                            self.execute(&mut ranges, &mut errors, &mut timings)?;
                        }
                    }
                }
            }
            if let Some((last_stage, domains)) = &mut input_domains {
                if stage_index == *last_stage {
                    input_domains = None;
                    continue;
                }
                crate::bindings::publish(domains, &stage.prefix_guarantees, &stage.element_guarantees,
                    |binding| buffers[binding].ty.size, |binding| (binding, 0), |target| buffers[target].count);
            }
        }
        Ok(())
    }
    fn execute(
        &self,
        ranges: &mut RangeWork<'_>,
        errors: &mut Vec<*mut c_void>,
        timings: &mut Option<&mut CpuRangeTimings>,
    ) -> Result<()> {
        let range_count = ranges.plan.ranges;
        if range_count == 0 {
            return Ok(());
        }
        errors.try_reserve_exact(range_count)?;
        let slots = &mut errors.spare_capacity_mut()[..range_count];
        unsafe {
            let error = capture_ranges(timings, ranges.stage, ranges.entry as usize, range_count, |timing| {
                ranges.run(slots.as_mut_ptr().cast(), timing)
            })?;
            crate::application::take_error(error)
        }
    }
}
