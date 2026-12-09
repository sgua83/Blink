//! 原生模块共用的实际 Frame C ABI；资源初始化数据仍由编译产物生产。
use super::Frame;
#[cfg(windows)]
mod native {
    use super::*;
    use crate::Value;
    use std::ffi::c_void;

    unsafe extern "C" {
        #[link_name = "blink.windows.native_error::new_native_error"]
        pub(crate) fn create_error(text: *const u8, length: usize) -> *mut c_void;
        #[link_name = "blink.windows.native_error::native_error_text"]
        fn error_text(error: *const c_void, length: *mut usize) -> *const u8;
        #[link_name = "blink.windows.native_error::drop_native_error"]
        fn release_error(error: *mut c_void);
        #[link_name = "blink.windows.native_error::join_native_errors"]
        fn join_errors(primary: *mut c_void, secondary: *mut c_void) -> *mut c_void;
        #[link_name = "blink.windows.native_error::consume_native_error_position"]
        fn consume_error_position(error: *mut c_void, base: usize, extent: usize);
        #[link_name = "blink.windows.native_error::native_error_position_consumed"]
        fn error_position_consumed(error: *const c_void, base: usize, extent: usize) -> u32;
    }

    struct NativeError(std::ptr::NonNull<c_void>);

    // The Rust owner receives the error after native cleanup. Shared reads borrow its immutable text.
    unsafe impl Send for NativeError {}
    unsafe impl Sync for NativeError {}

    impl NativeError {
        fn text(&self) -> &str {
            let mut length = 0;
            let bytes = unsafe { error_text(self.0.as_ptr(), &mut length) };
            unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(bytes, length)) }
        }
    }

    impl std::fmt::Display for NativeError {
        fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result { f.write_str(self.text()) }
    }
    impl std::fmt::Debug for NativeError {
        fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
            f.debug_struct("NativeError").field("message", &self.text()).finish()
        }
    }
    impl std::error::Error for NativeError {}
    impl Drop for NativeError {
        fn drop(&mut self) { unsafe { release_error(self.0.as_ptr()) } }
    }

    /// 只在所有原生消费者完成后，消费同一运行库交回的原拥有错误。
    pub(crate) unsafe fn take_error(error: *mut c_void) -> crate::Result<()> {
        match std::ptr::NonNull::new(error) {
            Some(owner) => Err(Box::new(NativeError(owner))),
            None => Ok(()),
        }
    }
    pub(crate) fn resource_symbol(name:&str)->Option<*const ()>{
        Some(match name{
            "blink_allocate"=>blink_allocate as *const (),
            "blink_task_start"=>blink_task_start as *const (),
            "blink_task_submit"=>blink_task_submit as *const (),
            "blink_task_wait"=>blink_task_wait as *const (),
            "blink_resize"=>blink_resize as *const (),
            "blink_run"=>blink_run as *const (),
            "blink_complete_field"=>blink_complete_field as *const (),
            "blink_destroy"=>blink_destroy as *const (),
            "blink_release"=>blink_release as *const (),
            "blink_upload"=>blink_upload as *const (),
            "blink_download"=>blink_download as *const (),
            "blink_address"=>blink_address as *const (),
            "blink_storage_address"=>blink_storage_address as *const (),
            "blink_error_message"=>blink_error_message as *const (),
            "blink_error_destroy"=>blink_error_destroy as *const (),
            "blink_error_join"=>blink_error_join as *const (),
            "blink_error_consume" => blink_error_consume as *const (),
            "blink_error_consumed"=>blink_error_consumed as *const (),
            _=>return None,
        })
    }
    use super::super::task::{self, Cleanup, Entry};

    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn blink_task_start(
        output: *mut u8, frame: *mut Frame, input: *const u8, worker: Entry, cleanup: Option<Cleanup>, index: u32,
    ) -> *mut c_void {
        finish(unsafe { task::start(&*frame,index as usize,worker,cleanup,input,output) }, |_| {})
    }

    /// The originating call has finished retiring its write inputs and owns this unsubmitted task.
    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn blink_task_submit(frame:*mut Frame, owner:*mut c_void, preparation:*mut c_void)->*mut c_void {
        finish(unsafe { task::submit(&mut *frame,owner,preparation) }, |_| {})
    }

    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn blink_task_wait(frame: *mut Frame, owner: *mut c_void, completion: *mut u8) -> *mut c_void {
        unsafe { task::wait(&mut *frame,owner,completion) }
    }

    pub(in crate::application) fn into_error(error: Box<dyn std::error::Error + Send + Sync>) -> *mut c_void {
        let text = error.to_string();
        unsafe { create_error(text.as_ptr(), text.len()) }
    }

    fn finish<T>(result: crate::Result<T>, output: impl FnOnce(T)) -> *mut c_void {
        match result {
            Ok(value) => { output(value); std::ptr::null_mut() }
            Err(error) => into_error(error),
        }
    }
    /// # Safety
    /// error是本运行库交回且仍由调用者唯一持有的非空错误；bytes可写一个usize。
    /// 返回文本只借用到该错误销毁；不会借用Frame。
    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn blink_error_message(error: *const c_void, bytes: *mut usize) -> *const u8 {
        unsafe { error_text(error, bytes) }
    }
    /// # Safety
    /// error是本运行库交回且仍由调用者唯一持有的非空错误；结束所有文本借用后恰好消费一次。
    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn blink_error_destroy(error: *mut c_void) {
        unsafe { release_error(error) };
    }
    /// # Safety
    /// primary和secondary是本运行库交回的两个独立、唯一拥有且无活动文本借用的错误。
    /// 同次消费二者并交回一个拥有错误；原primary分配继续承载全部实际错误文本。
    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn blink_error_join(primary:*mut c_void,secondary:*mut c_void)->*mut c_void {
        unsafe { join_errors(primary, secondary) }
    }

    pub(in crate::application) unsafe fn consumed(error:*mut c_void, address:usize, size:usize) {
        unsafe { consume_error_position(error, address, size) };
    }

    /// Record an owning position destroyed in storage borrowed from the caller.
    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn blink_error_consume(error: *mut c_void, address: usize, size: usize) {
        unsafe { consumed(error, address, size) };
    }

    /// Query the owning positions already destroyed on this native failure.
    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn blink_error_consumed(error:*const c_void, address:usize, size:usize)->u32 {
        unsafe { error_position_consumed(error, address, size) }
    }
    /// # Safety
    /// frame属于本运行库，ty是已绑定模块的实际类型索引；调用遵守独占所有权。
    /// output可写一个u32，仅成功时初始化。返回空指针表示成功，非空错误交由调用者消费。
    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn blink_allocate(
        output: *mut u32, frame: *mut Frame, ty: u32, count: u32,
    ) -> *mut c_void {
        let result = unsafe { &mut *frame }.allocate(ty, count);
        finish(result, |value| unsafe { output.write(value) })
    }
    /// # Safety
    /// frame／handle是唯一存储所有者；fill提供该Ty的有效普通值分量，
    /// 原地址与借用消费者已经结束，调用期间填充值存储保持有效。
    /// output只在成功时初始化；非空返回错误由调用者消费。
    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn blink_resize(
        output: *mut u32, frame: *mut Frame, handle: u32, count: u32, fill: *const u32,
    ) -> *mut c_void {
        let result = unsafe { (&mut *frame).resize(handle, count, fill) };
        finish(result, |value| unsafe { output.write(value) })
    }
    /// # Safety
    /// frame／program来自本次已绑定资源映像；data和values按该程序接口交付有效的
    /// 句柄和C布局标量数组。空数组同样具有有效对齐地址，借用保持到同步真实完成。
    /// 返回空指针表示成功；非空错误由调用者消费。
    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn blink_run(
        frame: *mut Frame, program: u32,
        data: *const blanguage::resource::DatasetBinding, values: *const Value,
        textures: *const *const blanguage::native::BufferAddress,
    ) -> *mut c_void {
        let plan = unsafe { &*frame }.definitions.programs[program as usize].layout();
        let data = unsafe { std::slice::from_raw_parts(data, plan.buffers().len()) };
        let count = plan.uniforms().iter().map(|value| value.ty.components.len()).sum();
        let values = unsafe { std::slice::from_raw_parts(values, count) };
        let groups = unsafe { std::slice::from_raw_parts(textures, plan.textures().len()) };
        let textures = groups.iter().zip(plan.textures()).flat_map(|(group, binding)| {
            let group = unsafe { std::slice::from_raw_parts(*group, binding.elements() as usize) };
            group.iter().map(|texture| unsafe { crate::cpu::CpuTextureBinding::from_raw(binding.dimension(), texture.address) })
        }).collect::<Vec<_>>();
        let result = unsafe { &mut *frame }.run(program, data, values, &textures);
        finish(result, |()| {})
    }
    /// # Safety
    /// frame／handle是原存储所有者；offset为其实际标量字段，完整初始化已经完成。
    /// intervals按该字段Scalar有序位交付共同闭区间，与原始known_mask／known_value固定位交集成立。
    /// 固定位仅用于整数，value只含mask内该Scalar有效位；limits是已经证明的u32上界快照。
    /// 非空limits仅用于u32字段。两数组具有有效对齐地址，仅同步借用。
    /// 编译器或可信外部实现担保实际字节及值域；任意外部输入不自动获得保证。
    /// 调用遵守Frame::complete_field的实际完成、原写区撤回、寿命及访问义务。
    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn blink_complete_field(
        frame: *mut Frame, handle: u32, offset: u32,
        intervals: *const blanguage::resource::ElementInterval, interval_count: usize,
        limits: *const u32, limit_count: usize,
        known_mask: u64, known_value: u64,
    ) {
        let intervals = unsafe { std::slice::from_raw_parts(intervals, interval_count) };
        let limits = unsafe { std::slice::from_raw_parts(limits, limit_count) };
        unsafe { (&mut *frame).complete_field(handle, offset, intervals, limits, (known_mask,known_value)) };
    }
    /// # Safety
    /// The factory table belongs to the linked application and stays live through its Frame.
    /// The error callback borrows its message only until it returns.
    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn blink_create_frame(
        factories: *const blanguage::resource::ModuleFactory,
        count: usize,
        on_error: unsafe extern "C" fn(*mut c_void, *const u8, usize),
        context: *mut c_void,
    ) -> *mut Frame {
        let factories = unsafe { std::slice::from_raw_parts(factories, count) };
        match unsafe { Frame::linked_frame(factories) } {
            Ok(frame) => Box::into_raw(Box::new(frame)),
            Err(error) => {
                let message = error.to_string();
                unsafe { on_error(context, message.as_ptr(), message.len()) };
                std::ptr::null_mut()
            }
        }
    }

    /// # Safety
    /// The caller holds the UTF-8 message for the duration of this call.
    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn blink_application_error(_context: *mut c_void, data: *const u8, bytes: usize) {
        let message = unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(data, bytes)) };
        eprintln!("{message}");
    }

    /// # Safety
    /// The root application hands over its owned error and Frame after their last consumer.
    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn blink_application_failed(frame: *mut Frame, error: *mut c_void) -> ! {
        let mut bytes = 0;
        let message = unsafe { blink_error_message(error, &mut bytes) };
        unsafe {
            blink_application_error(std::ptr::null_mut(), message, bytes);
            blink_error_destroy(error);
            blink_destroy(frame);
        }
        std::process::exit(1)
    }

    /// # Safety
    /// frame是本ABI创建且仍由调用者独占持有的实际Frame。
    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn blink_destroy(frame: *mut Frame) {
        drop(unsafe { Box::from_raw(frame) });
    }
    /// # Safety
    /// frame／handle来自当前仍持有该存储的Frame，释放遵守最后消费者。
    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn blink_release(frame: *mut Frame, handle: u32) {
        unsafe { &mut *frame }.release(handle);
    }
    /// # Safety
    /// frame／handle仍有效且调用遵守独占所有权；原操作按实际驻留状态交回结果。
    /// 返回空指针表示成功；非空错误由调用者消费。
    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn blink_upload(frame: *mut Frame, handle: u32) -> *mut c_void {
        let result = unsafe { &mut *frame }.upload(handle);
        finish(result, |()| {})
    }
    /// # Safety
    /// frame／handle仍有效且调用遵守独占所有权；原操作按实际驻留状态交回结果。
    /// 返回空指针表示成功；非空错误由调用者消费。
    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn blink_download(frame: *mut Frame, handle: u32) -> *mut c_void {
        let result = unsafe { &mut *frame }.download(handle);
        finish(result, |()| {})
    }
    /// # Safety
    /// frame／handle是存活的原资源，调用者保证真实目标位置、只读／可写权限、
    /// 写入范围及最后消费者前的存活；直接交回原存储指针，不创建错误结果。
    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn blink_address(
        frame: *mut Frame, handle: u32,
        offset: u64, bytes: u32, stride: u64, count: u32,
    ) -> *mut u32 {
        unsafe { (&mut *frame).address(handle, offset, bytes, stride, count) }
    }
    /// 借用原存储地址；不授予CPU访问权或延长存储寿命。
    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn blink_storage_address(frame: *mut Frame, handle: u32) -> u64 {
        unsafe { (&mut *frame).storage_address(handle) }
    }
}

#[cfg(windows)]
pub(crate) use native::{blink_error_destroy, blink_error_join, create_error, take_error};
#[cfg(windows)]
pub(super) use native::consumed;
#[cfg(windows)]
pub(crate) use native::resource_symbol;

#[cfg(windows)]
pub(super) use native::{blink_error_consumed, into_error};

pub(crate) fn store_host_error(error: crate::DataFileError) -> *mut std::ffi::c_void { Box::into_raw(Box::new(error)).cast() }
pub(crate) unsafe fn take_host_error(error: *mut std::ffi::c_void) -> crate::DataFileError { unsafe { *Box::from_raw(error.cast::<crate::DataFileError>()) } }

// The algorithm DLL borrows the linked layout and the existing execution owners.
pub(crate) mod library {
    use super::{store_host_error, take_error, take_host_error};
    use crate::{DataFileError, Dataset, Result, Value, error};
    use crate::{cpu::CpuProgram, vulkan::{Device, GpuProgram}};
    use blanguage::{ExecutableProgram, ir::{ExecutionPlan, Ty}, resource::{ModuleFactory, ModuleImage}};
    use std::{borrow::Borrow, ffi::{c_char, c_void}, ptr, slice};

    pub use blanguage::resource::LibraryBuffer as Buffer;

    pub enum LibraryProgram {
        Cpu(CpuProgram),
        Gpu { device: Device, program: GpuProgram },
    }

    impl LibraryProgram {
        #[cfg(feature = "compiler")]
        pub fn new(program: ExecutableProgram, backend: u32) -> Result<Self> {
            match backend {
                0 => Ok(Self::Cpu(CpuProgram::new(program)?)),
                1 => load_gpu(blanguage::spirv::compile_program(program).map_err(error)?),
                _ => Err(error("backend 必须为 CPU(0) 或 GPU(1)")),
            }
        }

        pub fn program(&self) -> &ExecutionPlan {
            match self {
                Self::Cpu(program) => program.program(),
                Self::Gpu { program, .. } => program.program(),
            }
        }

        /// # Safety
        /// The buffers contain the declared records and their nonempty inputs are initialized.
        /// Writes are exclusive. The caller holds the program during this synchronous call.
        pub unsafe fn run(&mut self, buffers: &[Buffer], values: &[Value]) -> Result<()> {
            let result = unsafe {
                run_values(ptr::from_mut(self).cast(), buffers.as_ptr(), buffers.len(), values.as_ptr(), values.len(), blink_library_host.0)
            };
            if !result.host.is_null() { return Err(unsafe { take_host_error(result.host) }); }
            unsafe { take_error(result.native) }
        }
    }

    fn load_gpu(image: blanguage::spirv::ProgramImage<ExecutableProgram>) -> Result<LibraryProgram> {
        let device = Device::for_program(image.program())?;
        let program = device.load(image)?;
        Ok(LibraryProgram::Gpu { device, program })
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct Text { data: *const u8, length: usize }
    impl From<&str> for Text {
        fn from(text: &str) -> Self { Self { data: text.as_ptr(), length: text.len() } }
    }
    #[repr(C)]
    struct Shape { buffers: usize, uniforms: usize }
    #[repr(C)]
    struct Binding { layout: *const c_void, name: Text, bytes: u32, stride: u32, reads: u32, writes: u32 }
    #[repr(C)]
    struct Uniform { layout: *const c_void, name: Text, components: usize, bytes: u32 }
    #[repr(C)]
    struct Outcome { native: *mut c_void, host: *mut c_void }

    #[repr(C)]
    struct Span<T> { data: *const T, count: usize }
    #[repr(C)]
    #[derive(Clone, Copy)]
    struct Invocation {
        state: *const c_void,
        binding: unsafe extern "C" fn(*const c_void, usize) -> Binding,
        copy: unsafe extern "C" fn(*const c_void, usize, usize, *const u8, *mut u8),
    }
    #[repr(C)]
    struct Inputs { buffers: Span<Buffer>, values: Span<Value>, outputs: Span<usize> }
    #[repr(C)]
    struct Storage { words: *mut u32, error: *mut c_void }
    #[repr(C)]
    #[derive(Clone, Copy)]
    struct Host {
        shape: unsafe extern "C" fn(*const c_void) -> Shape,
        binding: unsafe extern "C" fn(*const c_void, usize) -> Binding,
        uniform: unsafe extern "C" fn(*const c_void, usize) -> Uniform,
        decode: unsafe extern "C" fn(*const c_void, *const c_void, *mut Value),
        copy: unsafe extern "C" fn(*const c_void, usize, usize, *const u8, *mut u8),
        execute: unsafe extern "C" fn(Invocation, *const c_void, Inputs) -> *mut c_void,
        open: unsafe extern "C" fn(u32, &ModuleImage, *const ModuleFactory, usize, *mut *mut c_void) -> *mut c_void,
        drop: unsafe extern "C" fn(*mut c_void),
        report: unsafe extern "C" fn(*mut c_void, *mut c_char, usize) -> i32,
    }

    unsafe extern "C" {
        #[link_name = "codec.library_call::run_library_values"]
        fn run_values(loaded: *const c_void, buffers: *const Buffer, count: usize,
            values: *const Value, value_count: usize, host: Host) -> Outcome;
        #[link_name = "codec.library_call::read_library_page"]
        fn read_page(call: Invocation, index: usize, start: usize, target: *mut u8, bytes: usize);
        #[link_name = "codec.library_call::prepare_library_inputs"]
        fn prepare(call: Invocation, context: *mut c_void,
            allocate: unsafe extern "C" fn(*mut c_void, usize, u32) -> Storage) -> *mut c_void;
        #[link_name = "codec.library_call::publish_library_outputs"]
        fn publish(call: Invocation, context: *const c_void, compact: u32,
            data: unsafe extern "C" fn(*const c_void, usize) -> *const u32);
        #[link_name = "codec.library_call::library_status"]
        fn write_status(text: Text, message: *mut c_char, capacity: usize, code: i32) -> i32;
    }

    unsafe fn borrowed<'a, T>(data: *const T, length: usize) -> &'a [T] {
        if length == 0 { &[] } else { unsafe { slice::from_raw_parts(data, length) } }
    }

    unsafe extern "C" fn shape(loaded: *const c_void) -> Shape {
        let layout = unsafe { &*loaded.cast::<LibraryProgram>() }.program();
        Shape { buffers: layout.buffers().len(), uniforms: layout.uniforms().len() }
    }
    unsafe extern "C" fn binding(loaded: *const c_void, index: usize) -> Binding {
        let row = &unsafe { &*loaded.cast::<LibraryProgram>() }.program().buffers()[index];
        Binding { layout: ptr::from_ref(&row.ty).cast(), name: row.name.as_str().into(), bytes: row.ty.size, stride: row.stride,
            reads: u32::from(row.access.reads()), writes: u32::from(row.access.writes()) }
    }
    unsafe extern "C" fn uniform(loaded: *const c_void, index: usize) -> Uniform {
        let row = &unsafe { &*loaded.cast::<LibraryProgram>() }.program().uniforms()[index];
        Uniform { layout: ptr::from_ref(&row.ty).cast(), name: row.name.as_str().into(), components: row.ty.components.len(), bytes: row.ty.size }
    }
    unsafe extern "C" fn decode(layout: *const c_void, input: *const c_void, output: *mut Value) {
        unsafe { (&*layout.cast::<Ty>()).decode_packed_uniform(input, output); }
    }
    unsafe extern "C" fn copy(layout: *const c_void, count: usize, stride: usize, input: *const u8, output: *mut u8) {
        unsafe { (&*layout.cast::<Ty>()).copy_initialized_fields(count, stride, input, output); }
    }

    // The generated Win64 entries pass this aligned aggregate indirectly.
    #[repr(C, align(16))]
    struct AlignedHost(Host);
    #[unsafe(no_mangle)]
    static blink_library_host: AlignedHost = AlignedHost(Host { shape, binding, uniform, decode, copy, execute,
        open, drop: drop_program, report });

    unsafe extern "C" fn execute(call: Invocation, loaded: *const c_void, inputs: Inputs) -> *mut c_void {
        invoke(call, unsafe { &*loaded.cast::<LibraryProgram>() }, inputs).err().map_or(ptr::null_mut(), store_host_error)
    }

    type CpuInput<'a> = (&'a ExecutionPlan, Vec<Dataset>);

    unsafe extern "C" fn allocate(context: *mut c_void, index: usize, count: u32) -> Storage {
        let (layout, datasets) = unsafe { &mut *context.cast::<CpuInput<'_>>() };
        match Dataset::new(*layout, index, count) {
            Ok(mut dataset) => {
                let words = dataset.words_mut().as_mut_ptr();
                datasets.push(dataset);
                Storage { words, error: ptr::null_mut() }
            }
            Err(error) => Storage { words: ptr::null_mut(), error: store_host_error(error) },
        }
    }

    unsafe extern "C" fn output<T: Borrow<Dataset>>(context: *const c_void, index: usize) -> *const u32 {
        let datasets = unsafe { &*context.cast::<&[T]>() };
        datasets[index].borrow().words().as_ptr()
    }

    fn invoke(call: Invocation, loaded: &LibraryProgram, inputs: Inputs) -> Result<()> {
        let buffers = unsafe { borrowed(inputs.buffers.data, inputs.buffers.count) };
        let values = unsafe { borrowed(inputs.values.data, inputs.values.count) };
        let outputs = unsafe { borrowed(inputs.outputs.data, inputs.outputs.count) };
        match loaded {
            LibraryProgram::Cpu(program) => {
                let mut input = (program.program(), Vec::with_capacity(buffers.len()));
                let failure = unsafe { prepare(call, ptr::from_mut(&mut input).cast(), allocate) };
                if !failure.is_null() { return Err(unsafe { take_host_error(failure) }); }
                program.run(&mut input.1, values)?;
                unsafe { publish(call, ptr::from_ref(&input.1.as_slice()).cast(), 0, output::<Dataset>); }
            }
            LibraryProgram::Gpu { device, program } => {
                let inputs = program.program().buffers().iter().zip(buffers.iter().map(|buffer| buffer.count));
                let uploaded = device.upload_fields(inputs, |index, start, page| unsafe {
                    read_page(call, index, start, page.as_mut_ptr(), page.len());
                })?;
                let completed = program.submit(uploaded, values)?.wait().map_err(|(error, _)| error)?;
                let mut requested = outputs.iter().copied().peekable();
                let downloads = completed.into_datasets().into_iter().enumerate()
                    .filter_map(|(index, dataset)| requested.next_if_eq(&index).map(|_| dataset)).collect::<Vec<_>>();
                let downloaded = device.download_domains(downloads.into())?;
                unsafe { publish(call, ptr::from_ref(&downloaded.datasets().as_slice()).cast(), 1, output::<crate::cpu::CpuDataset>); }
            }
        }
        Ok(())
    }

    unsafe extern "C" fn open(
        backend: u32, image: &ModuleImage, factories: *const ModuleFactory, count: usize, output: *mut *mut c_void,
    ) -> *mut c_void {
        let open = || {
            let bytes = unsafe { borrowed(image.data, image.bytes) };
            if backend == 1 {
                let image = unsafe { blanguage::spirv::ProgramImage::<ExecutableProgram>::from_compiler_output_bytes(bytes) }?;
                return load_gpu(image);
            }
            let code = unsafe { borrowed(image.code, image.codes) };
            let image = unsafe { blanguage::resource::decode_linked_program::<ExecutableProgram>(bytes) }?;
            let factories = (!factories.is_null()).then(|| unsafe { borrowed(factories, count) });
            Ok(LibraryProgram::Cpu(unsafe { CpuProgram::from_linked_indices(image, code, factories) }?))
        };
        match open() {
            Ok(loaded) => { unsafe { output.write(Box::into_raw(Box::new(loaded)).cast()); } ptr::null_mut() }
            Err(error) => store_host_error(error),
        }
    }
    unsafe extern "C" fn drop_program(loaded: *mut c_void) {
        drop(unsafe { Box::from_raw(loaded.cast::<LibraryProgram>()) });
    }

    /// # Safety
    /// Data points to this uniform's initialized C fields.
    pub unsafe fn uniform_values(data: *const c_void, ty: &Ty) -> Vec<Value> {
        let mut values = Vec::with_capacity(ty.components.len());
        unsafe {
            ty.decode_packed_uniform(data, values.as_mut_ptr());
            values.set_len(ty.components.len());
        }
        values
    }

    /// # Safety
    /// Positive capacity means the caller owns that many writable bytes.
    pub unsafe fn status(result: Result<()>, message: *mut c_char, capacity: usize) -> i32 {
        let code = if result.is_ok() { 0 } else { -1 };
        let text = if capacity > 1 { result.err().map(|error| error.to_string()).unwrap_or_default() } else { String::new() };
        unsafe { write_status(text.as_str().into(), message, capacity, code) }
    }
    unsafe extern "C" fn report(error: *mut c_void, message: *mut c_char, capacity: usize) -> i32 {
        unsafe { status(Err(take_host_error(error)), message, capacity) }
    }
}
