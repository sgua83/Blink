//! CPU代码映像由编译器与执行器共用；x64发射只属于compiler角色。
mod image {
    //! 已编译CPU映像与范围ABI；编译器和执行器共享同一份代码及布局。
    use crate::ir::ExecutionPlan;
    use crate::codec::contracts::Bytes;
    use std::{ffi::c_void, fmt, marker::PhantomData, ptr::NonNull, slice};

    /// CPU范围入口的同一绑定表：原地址和实际记录步长。纹理槽只消费地址。
    #[repr(C)]
    #[derive(Clone, Copy, Debug)]
    pub struct BufferAddress {
        pub address: *mut u32,
        pub stride: usize,
    }
    /// 同一CPU范围入口：空指针成功，非空是调用者唯一拥有的原资源错误；算法结果仅写入output。
    /// buffers、uniforms及output由本次调用保持到入口完成；无算法结果时output不解引用。
    pub type RangeEntry = unsafe extern "C" fn(
        *const BufferAddress, *const u32, u32, u32, *mut u32,
    ) -> *mut std::ffi::c_void;

    #[cfg(feature = "compiler")]
    #[repr(C)]
    pub(super) struct BorrowedBytes {
        pub(super) data: *const std::ffi::c_void,
        pub(super) length: usize,
    }

    #[cfg(feature = "compiler")]
    impl BorrowedBytes {
        pub(super) fn new<T>(items: &[T]) -> Self {
            Self { data: items.as_ptr().cast(), length: items.len() }
        }
    }

    #[cfg(feature = "compiler")]
    #[repr(u32)]
    enum RelocationKind {
        Print,
        External,
        Function,
    }

    #[cfg(feature = "compiler")]
    #[repr(C)]
    #[doc(hidden)]
    pub struct RelocationRow {
        first: BorrowedBytes,
        second: BorrowedBytes,
        offset: usize,
        kind: RelocationKind,
        scalar: u32,
    }

    #[derive(Clone, Copy)]
    #[repr(C)]
    pub struct NcBytes {
        pub data: *const u8,
        pub length: usize,
    }

    #[derive(Clone, Copy)]
    #[repr(C)]
    pub struct NcSummary {
        pub bytes: NcBytes,
        pub unwind: NcBytes,
        pub tails: NcBytes,
        pub saved_abi: NcBytes,
        pub saved_ops: NcBytes,
        pub function_end: usize,
        pub reloc_count: usize,
        pub call_count: usize,
        pub ref_count: usize,
        pub stack_bytes: u32,
        pub has_tails: u32,
        pub has_refs: u32,
        pub has_saved_sources: u32,
    }

    #[derive(Clone, Copy)]
    #[repr(C)]
    pub struct NcRelocView {
        pub offset: usize,
        pub kind: u32,
        pub scalar: u32,
        pub first: NcBytes,
        pub second: NcBytes,
    }

    #[cfg(feature = "compiler")]
    #[derive(Clone, Debug)]
    pub(super) struct EmittedSources {
        pub(super) operation_ranges: Option<Vec<OperationRange>>,
        pub(super) function_abi: Option<FunctionAbi>,
    }

    unsafe extern "C" {
        #[link_name = "codec.native_code_store::native_code_empty"]
        fn native_code_empty() -> *mut c_void;
        #[cfg(feature = "compiler")]
        #[link_name = "codec.native_code_store::native_code_for_emission"]
        fn native_code_for_emission() -> *mut c_void;
        #[link_name = "codec.native_code_store::native_code_clone"]
        fn native_code_clone(handle: *mut c_void) -> *mut c_void;
        #[link_name = "codec.native_code_store::native_code_drop"]
        fn native_code_drop(handle: *mut c_void);
        #[cfg(feature = "compiler")]
        #[link_name = "codec.native_code_store::native_code_take_layout"]
        fn native_code_take_layout(handle: *mut c_void) -> *mut c_void;
        #[link_name = "codec.native_code_store::native_code_summary"]
        fn native_code_summary(handle: *mut c_void) -> NcSummary;
        #[link_name = "codec.native_code_store::native_code_reloc"]
        fn native_code_reloc(handle: *mut c_void, index: usize) -> NcRelocView;
        #[cfg(feature = "compiler")]
        #[link_name = "codec.native_code_store::native_code_apply_restored"]
        fn native_code_apply_restored(
            handle: *mut c_void, tails: NcBytes, has_refs: u32, refs: NcBytes, abi: NcBytes, ops: NcBytes,
        );
        #[cfg(feature = "compiler")]
        #[link_name = "codec.native_code_store::native_code_encode_tail_refs"]
        fn native_code_encode_tail_refs(
            handle: *mut c_void, output: *mut c_void, append: unsafe extern "C" fn(*mut c_void, *const u8, usize),
        );
        #[cfg(feature = "compiler")]
        #[link_name = "codec.native_code_store::native_code_encode_saved_sources"]
        fn native_code_encode_saved_sources(
            handle: *mut c_void, output: *mut c_void, append: unsafe extern "C" fn(*mut c_void, *const u8, usize),
        );
    }

    #[repr(C)]
    pub struct NativeCode {
        handle: NonNull<c_void>,
        #[cfg(feature = "compiler")]
        emitted: Option<Box<EmittedSources>>,
    }

    unsafe impl Send for NativeCode {}
    unsafe impl Sync for NativeCode {}

    impl NativeCode {
        pub(crate) fn empty() -> Self {
            Self {
                handle: NonNull::new(unsafe { native_code_empty() }).expect("B native_code_empty returned null"),
                #[cfg(feature = "compiler")]
                emitted: None,
            }
        }
        #[cfg(feature = "compiler")]
        pub(super) fn for_emission() -> Self {
            Self {
                handle: NonNull::new(unsafe { native_code_for_emission() }).expect("B native_code_for_emission returned null"),
                emitted: Some(Box::new(EmittedSources { operation_ranges: None, function_abi: None })),
            }
        }
        pub(crate) fn handle(&self) -> *mut c_void { self.handle.as_ptr() }
        pub(crate) fn handle_slot(&mut self) -> *mut *mut c_void { &raw mut self.handle as *mut *mut c_void }
        pub(crate) fn clear_emitted(&mut self) {
            #[cfg(feature = "compiler")]
            { self.emitted = None; }
        }
        #[doc(hidden)]
        pub fn summary(&self) -> NcSummary {
            unsafe { native_code_summary(self.handle.as_ptr()) }
        }
        #[doc(hidden)]
        pub fn reloc_view(&self, index: usize) -> NcRelocView {
            unsafe { native_code_reloc(self.handle.as_ptr(), index) }
        }
        pub fn bytes(&self) -> &[u8] {
            let s = self.summary();
            if s.bytes.length == 0 { &[] } else { unsafe { slice::from_raw_parts(s.bytes.data, s.bytes.length) } }
        }
        fn function_relocations(&self) -> impl Iterator<Item = &str> {
            let count = self.summary().reloc_count;
            (0..count).filter_map(|index| {
                let r = self.reloc_view(index);
                (r.kind == 2).then(|| {
                    let raw = if r.first.length == 0 { &[] } else {
                        unsafe { slice::from_raw_parts(r.first.data, r.first.length) }
                    };
                    unsafe { std::str::from_utf8_unchecked(raw) }
                })
            })
        }
        #[cfg(feature = "compiler")]
        pub(super) fn set_emitted(&mut self, operation_ranges: Vec<OperationRange>, function_abi: Option<FunctionAbi>) {
            self.emitted = Some(Box::new(EmittedSources {
                operation_ranges: Some(operation_ranges),
                function_abi,
            }));
        }
        #[cfg(feature = "compiler")]
        pub(crate) fn take_layout(&mut self) -> Option<Self> {
            let handle = NonNull::new(unsafe { native_code_take_layout(self.handle.as_ptr()) })?;
            let emitted = self.emitted.take();
            Some(Self { handle, emitted })
        }
        #[cfg(feature = "compiler")]
        pub(crate) fn apply_restored(&mut self, tails: NcBytes, has_refs: u32, refs: NcBytes, abi: NcBytes, ops: NcBytes) {
            self.emitted = None;
            unsafe { native_code_apply_restored(self.handle.as_ptr(), tails, has_refs, refs, abi, ops) };
        }
        #[cfg(feature = "compiler")]
        pub(crate) fn encode_tail_refs(&self, writer: &mut crate::codec::Writer) {
            unsafe {
                native_code_encode_tail_refs(self.handle.as_ptr(), std::ptr::from_mut(writer).cast(), crate::codec::contracts::append);
            }
        }
        #[cfg(feature = "compiler")]
        pub(crate) fn encode_sources(&self, writer: &mut crate::codec::Writer) {
            use crate::codec::Encode;
            if let Some(emitted) = &self.emitted {
                emitted.function_abi.encode(writer);
                emitted.operation_ranges.encode(writer);
            } else if self.summary().has_saved_sources != 0 {
                unsafe {
                    native_code_encode_saved_sources(self.handle.as_ptr(), std::ptr::from_mut(writer).cast(), crate::codec::contracts::append);
                }
            } else {
                false.encode(writer);
                false.encode(writer);
            }
        }
        #[cfg(feature = "compiler")]
        pub(super) fn write_origin(&self, selection: super::material::ObservationRange, kind: u32, output: super::ArtifactSink) {
            if let Some(emitted) = &self.emitted {
                match (kind, &emitted.function_abi, &emitted.operation_ranges) {
                    (0, Some(abi), _) => super::material::write_emitted_abi(abi, selection, output),
                    (1, _, Some(ranges)) => super::material::write_emitted_operations(ranges, selection, output),
                    _ => output.append("null"),
                }
                return;
            }
            let s = self.summary();
            if s.has_saved_sources != 0 {
                let raw = if kind == 0 { s.saved_abi } else { s.saved_ops };
                super::material::write_saved_origin(raw.data, raw.length, selection, kind, output);
            } else {
                output.append("null");
            }
        }
    }

    impl Clone for NativeCode {
        fn clone(&self) -> Self {
            Self {
                handle: NonNull::new(unsafe { native_code_clone(self.handle.as_ptr()) }).expect("B native_code_clone returned null"),
                #[cfg(feature = "compiler")]
                emitted: self.emitted.clone(),
            }
        }
    }

    impl Drop for NativeCode {
        fn drop(&mut self) {
            unsafe { native_code_drop(self.handle.as_ptr()) };
        }
    }

    impl fmt::Debug for NativeCode {
        fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
            let s = self.summary();
            f.debug_struct("NativeCode")
                .field("bytes", &s.bytes.length)
                .field("relocations", &s.reloc_count)
                .field("stack_bytes", &s.stack_bytes)
                .field("function_end", &s.function_end)
                .finish()
        }
    }
    #[cfg(feature = "compiler")]
    #[derive(Clone, Debug)]
    pub struct OperationRange {
        pub start: usize,
        pub end: usize,
        pub includes_nested_operations: bool,
        pub origin: crate::ir::OperationOrigin,
    }
    #[cfg(feature = "compiler")]
    #[derive(Clone, Debug)]
    pub struct FunctionAbi {
        pub definition: Option<crate::ir::SourceOrigin>,
        pub instance: Option<String>,
        pub ranges: Vec<AbiRange>,
    }
    #[cfg(feature = "compiler")]
    #[derive(Clone, Debug)]
    pub struct AbiRange {
        pub start: usize,
        pub end: usize,
        pub kind: AbiRangeKind,
    }
    #[cfg(feature = "compiler")]
    #[derive(Clone, Debug)]
    #[repr(C, u32)]
    pub enum AbiRangeKind {
        HiddenResultHome { slot: usize },
        ParameterHome { slot: usize, parameter_index: usize, origin: Option<std::sync::Arc<crate::ir::ParameterOrigin>> },
        ParameterInput { slot: usize, parameter_index: usize, origin: Option<std::sync::Arc<crate::ir::ParameterOrigin>> },
        ScratchSave,
        ScratchRestore,
        FrameAllocate { bytes: u32 },
        FrameRelease { bytes: u32 },
        NonvolatileSave,
        NonvolatileRestore,
        ResultAddressSave { stack_offset: u32 },
        IndirectResult { stack_offset: u32 },
        FloatResult,
        IntegerResult,
        FallibleSuccessStatus,
        FunctionReturn,
        ParallelRange { part: ParallelRangePart, origin: crate::ir::OperationOrigin },
    }
    #[cfg(feature = "compiler")]
    #[derive(Clone, Copy, Debug)]
    #[repr(C, u32)]
    pub enum ParallelRangePart {
        Enter { frame_bytes: u32 },
        ScalarBounds,
        ScalarSelection { binding: usize, offset: u32 },
        ScalarAdvance,
        ScalarBackEdge,
        Exit { frame_bytes: u32 },
        PacketBounds,
        PacketCollect { binding: usize, offset: u32 },
        PacketAdvance,
        PacketBackEdge,
        PacketTail,
        TileInputBoundary { width: u32 },
        TileInputCopy { binding: usize, source_offset: u32, storage_offset: u32, unit_bytes: u32 },
        TileBase { storage_offset: u32 },
        TilePhaseEnter { phase: usize },
        TilePhaseAdvance { phase: usize },
        TilePrivatePointer { phase: usize, restore: bool },
        TilePrivate { phase: usize, restore: bool, local: bool, slot: usize, storage_offset: u32, scalar: crate::ir::Scalar },
        TilePublishPointer { tile: usize },
        TilePublishLoad { tile: usize, word: u32, value: usize, scalar: crate::ir::Scalar },
        TilePublishShift { tile: usize, word: u32, value: usize, scalar: crate::ir::Scalar, part: u32 },
        TilePublishStore { tile: usize, word: u32, value: usize, scalar: crate::ir::Scalar, part: u32, storage_offset: u32, unit_bytes: u32 },
        TileCollective { tile: usize, word: u32, result: usize, scalar: crate::ir::Scalar, operation: crate::ir::TileOp, part: TileCollectivePart },
    }
    #[cfg(feature = "compiler")]
    #[derive(Clone, Copy, Debug)]
    #[repr(C, u32)]
    pub enum TileCollectivePart {
        Setup { input_offset: u32, output_offset: u32, length_offset: u32, plane_stride: u32 },
        Identity { bits: crate::ir::Bits },
        ScanOutput,
        Accumulate { input_high_delta: u32, loop_start: usize },
        Fill { length_offset: u32, loop_start: usize },
    }
    #[derive(Clone, Copy, Debug)]
    #[repr(C, u32)]
    pub enum RangeResult {
        None,
        Values(usize),
    }
    impl RangeResult {
        pub fn words(self) -> usize {
            match self {
                Self::None => 0,
                Self::Values(n) => n,
            }
        }
    }
    #[derive(Clone, Debug)]
    #[repr(C, u32)]
    pub enum ContinuationCode<C = NativeCode> {
        ReductionTail(C),
        ScanAdd(C),
        CompactScatter(C),
        SegmentedFinish(C),
        Scan {
            prefix: C,
            apply: C,
            source: usize,
            target: usize,
        },
    }
    #[derive(Clone, Debug)]
    #[repr(C)]
    pub struct SortCode<C = NativeCode> {
        pub source: usize,
        pub target: usize,
        pub initialize: Vec<C>,
        pub histogram: C,
        pub scatter: C,
        pub gather: C,
    }
    #[derive(Clone, Debug)]
    #[repr(C, u32)]
    pub enum StageCode<C = NativeCode> {
        Element {
            main: C,
            continuation: Option<ContinuationCode<C>>,
            result: RangeResult,
        },
        Sort(SortCode<C>),
    }
    #[derive(Clone, Debug)]
    pub struct ProgramImage<P, C = NativeCode> {
        program: ExecutionPlan,
        marker: std::marker::PhantomData<fn() -> P>,
        stages: Vec<StageCode<C>>,
        functions: Vec<(String, C)>,
        pub(crate) resources: Option<crate::resource::Module<C>>,
        pub(crate) module_code: Option<super::ModuleCode>,
    }

    #[repr(C)]
    struct ElementFields<C> {
        main: C,
        continuation: Option<ContinuationCode<C>>,
        result: RangeResult,
    }

    #[repr(C)]
    struct ScanFields<C> {
        prefix: C,
        apply: C,
        source: usize,
        target: usize,
    }

    #[repr(C)]
    struct CpuStageLayout {
        payload: usize,
        element_continuation: usize,
        element_result: usize,
        sort_initialize: usize,
        sort_entries: usize,
        continuation_payload: usize,
        scan_source: usize,
        code_bytes: usize,
    }

    impl CpuStageLayout {
        // StageCode and ContinuationCode are C tagged unions. Rust supplies the
        // offsets of the actual monomorphized payloads lent to the B image owner.
        const fn of<C>() -> Self {
            use std::mem::{align_of, offset_of, size_of};
            Self {
                payload: align_of::<StageCode<C>>(),
                element_continuation: offset_of!(ElementFields<C>, continuation),
                element_result: offset_of!(ElementFields<C>, result),
                sort_initialize: offset_of!(SortCode<C>, initialize),
                sort_entries: offset_of!(SortCode<C>, histogram),
                continuation_payload: align_of::<ContinuationCode<C>>(),
                scan_source: offset_of!(ScanFields<C>, source),
                code_bytes: size_of::<C>(),
            }
        }
    }

    #[repr(C)]
    struct CpuCodeSlots {
        first: *mut c_void,
        second: *mut c_void,
        third: *mut c_void,
    }

    #[repr(C)]
    pub(super) struct CpuCodeParts {
        entries: CpuCodeSlots,
        pub(super) initialize: *mut c_void,
    }

    impl CpuCodeParts {
        pub(super) fn new<C>(
            initialize: &mut Vec<C>, [first, second, third]: &mut [Option<C>; 3],
        ) -> Self {
            Self {
                entries: CpuCodeSlots {
                    first: std::ptr::from_mut(first).cast(),
                    second: std::ptr::from_mut(second).cast(),
                    third: std::ptr::from_mut(third).cast(),
                },
                initialize: std::ptr::from_mut(initialize).cast(),
            }
        }

        pub(super) fn entries(self) -> [*mut c_void; 3] {
            [self.entries.first, self.entries.second, self.entries.third]
        }
    }

    #[repr(C)]
    pub(super) struct CpuStageFields {
        pub(super) kind: u32,
        pub(super) result: u32,
        pub(super) words: usize,
        pub(super) source: usize,
        pub(super) target: usize,
        pub(super) code: CpuCodeParts,
    }

    type SlotMove = unsafe extern "C" fn(*mut c_void, *mut c_void);
    type SlotView = unsafe extern "C" fn(*mut c_void) -> *mut c_void;

    #[repr(C)]
    pub(super) struct CpuStageWrite {
        output: *mut c_void,
        continuation: *mut c_void,
        layout: CpuStageLayout,
        move_code: SlotMove,
        move_initializers: SlotMove,
        put_continuation: SlotMove,
    }

    impl CpuStageWrite {
        pub(super) fn new<C>(
            output: *mut StageCode<C>,
            continuation: &mut std::mem::MaybeUninit<ContinuationCode<C>>,
        ) -> Self {
            Self {
                output: output.cast(),
                continuation: continuation.as_mut_ptr().cast(),
                layout: CpuStageLayout::of::<C>(),
                move_code: move_cpu_code::<C>,
                move_initializers: move_cpu_initializers::<C>,
                put_continuation: put_cpu_continuation::<C>,
            }
        }
    }

    unsafe extern "C" {
        #[link_name = "codec.resource_image::write_cpu_stage"]
        fn write_cpu_stage(fields: CpuStageFields, out: CpuStageWrite);
        #[link_name = "codec.resource_image::cpu_stage_code"]
        fn cpu_stage_code(stage: *mut c_void, layout: CpuStageLayout, view_continuation: SlotView) -> CpuStageFields;
    }

    unsafe extern "C" fn move_cpu_code<C>(source: *mut c_void, dest: *mut c_void) {
        // B only consumes entries whose emission completed.
        let code = unsafe { (&mut *source.cast::<Option<C>>()).take().unwrap_unchecked() };
        unsafe { dest.cast::<C>().write(code) };
    }

    unsafe extern "C" fn move_cpu_initializers<C>(source: *mut c_void, dest: *mut c_void) {
        unsafe { dest.cast::<Vec<C>>().write(std::mem::take(&mut *source.cast::<Vec<C>>())) };
    }

    unsafe extern "C" fn put_cpu_continuation<C>(dest: *mut c_void, code: *mut c_void) {
        let continuation = if code.is_null() { None } else { Some(unsafe { code.cast::<ContinuationCode<C>>().read() }) };
        unsafe { dest.cast::<Option<ContinuationCode<C>>>().write(continuation) };
    }

    unsafe extern "C" fn view_cpu_continuation<C>(slot: *mut c_void) -> *mut c_void {
        let value = unsafe { &*slot.cast::<Option<ContinuationCode<C>>>() };
        value.as_ref().map_or(std::ptr::null_mut(), |value| std::ptr::from_ref(value).cast_mut().cast())
    }

    unsafe extern "C" fn view_cpu_continuation_mut<C>(slot: *mut c_void) -> *mut c_void {
        let value = unsafe { &mut *slot.cast::<Option<ContinuationCode<C>>>() };
        value.as_mut().map_or(std::ptr::null_mut(), |value| std::ptr::from_mut(value).cast())
    }

    impl<C> StageCode<C> {
        pub(super) fn fields(&self) -> CpuStageFields {
            unsafe {
                cpu_stage_code(std::ptr::from_ref(self).cast_mut().cast(), CpuStageLayout::of::<C>(), view_cpu_continuation::<C>)
            }
        }

        fn entries(&self) -> impl Iterator<Item = &C> {
            let code = self.fields().code;
            let initialize = unsafe { code.initialize.cast::<Vec<C>>().as_ref() };
            initialize.into_iter().flatten().chain(code.entries().into_iter()
                .filter_map(|entry| unsafe { entry.cast::<C>().as_ref() }))
        }

        #[cfg(feature = "compiler")]
        fn entries_mut(&mut self) -> impl Iterator<Item = &mut C> {
            let code = unsafe {
                cpu_stage_code(std::ptr::from_mut(self).cast(), CpuStageLayout::of::<C>(), view_cpu_continuation_mut::<C>)
            }.code;
            let initialize = unsafe { code.initialize.cast::<Vec<C>>().as_mut() };
            initialize.into_iter().flatten().chain(code.entries().into_iter()
                .filter_map(|entry| unsafe { entry.cast::<C>().as_mut() }))
        }

        pub(crate) fn map_code<D>(self, mut code: impl FnMut(C) -> D) -> StageCode<D> {
            let mut stage = std::mem::ManuallyDrop::new(self);
            let mut fields = unsafe {
                cpu_stage_code(std::ptr::from_mut(&mut *stage).cast(), CpuStageLayout::of::<C>(), view_cpu_continuation_mut::<C>)
            };
            // Move every owned payload into typed slots before invoking the mapping.
            // The stage and its optional continuation hold only these values and copy fields.
            let initialize = if fields.code.initialize.is_null() { Vec::new() }
                else { unsafe { fields.code.initialize.cast::<Vec<C>>().read() } };
            let entries = fields.code.entries().map(|entry| {
                if entry.is_null() { None } else { Some(unsafe { entry.cast::<C>().read() }) }
            });
            let mut initialize = initialize.into_iter().map(&mut code).collect();
            let mut entries = entries.map(|entry| entry.map(&mut code));
            fields.code = CpuCodeParts::new(&mut initialize, &mut entries);
            let mut output = std::mem::MaybeUninit::uninit();
            let mut continuation = std::mem::MaybeUninit::uninit();
            unsafe {
                write_cpu_stage(fields, CpuStageWrite::new(output.as_mut_ptr(), &mut continuation));
                output.assume_init()
            }
        }
    }

    impl<P, C> ProgramImage<P, C> {
        /// # Safety
        /// The original image must satisfy the entry requirements of `Q`.
        #[cfg(feature = "compiler")]
        pub(crate) unsafe fn with_entry_type<Q>(self) -> ProgramImage<Q, C> {
            let Self { program, marker: _, stages, functions, resources, module_code } = self;
            ProgramImage { program, marker: std::marker::PhantomData, stages, functions, resources, module_code }
        }

        /// 恢复本版本编译器输出的原生代码与执行布局。
        ///
        /// # Safety
        /// 必须来自本版本编译器的同一个P入口，携带完整机器码／重定位或同源原生代码绑定、
        /// 入口 ABI、调度及前缀关系；不得由宿主输入构造或伪造条件模板的证明。
        #[doc(hidden)]
        pub unsafe fn from_compiler_output(program: ExecutionPlan, stages: Vec<StageCode<C>>, functions: Vec<(String, C)>, resources: Option<crate::resource::Module<C>>) -> Self {
            Self {
                program,
                stages,
                functions,
                resources,
                module_code: None,
                marker: std::marker::PhantomData,
            }
        }
        pub fn program(&self) -> &ExecutionPlan {
            &self.program
        }
        pub fn stages(&self) -> &[StageCode<C>] {
            &self.stages
        }
        pub fn functions(&self) -> &[(String, C)] { &self.functions }
        pub fn module_code(&self) -> Option<&super::ModuleCode> { self.module_code.as_ref() }
        fn stage_code(stages: &[StageCode<C>]) -> impl Iterator<Item = &C> {
            stages.iter().flat_map(StageCode::entries)
        }
        fn own_code<'a>(stages: &'a [StageCode<C>], functions: &'a [(String, C)]) -> impl Iterator<Item = &'a C> {
            Self::stage_code(stages).chain(functions.iter().map(|(_, code)| code))
        }
        /// Number of code entries in this image's stages, before its ordinary functions.
        #[doc(hidden)]
        pub fn stage_code_count(&self) -> usize {
            Self::stage_code(&self.stages).count()
        }
        fn cpu_resources(resources: Option<&crate::resource::Module<C>>) -> impl Iterator<Item = &ProgramImage<crate::TemplateProgram, C>> {
            resources.into_iter().flat_map(|module| &module.images)
                .filter_map(|image| match image { crate::resource::Image::Cpu(image) => Some(image), _ => None })
        }
        fn image_code<'a>(
            stages: &'a [StageCode<C>], functions: &'a [(String, C)], resources: Option<&'a crate::resource::Module<C>>,
        ) -> impl Iterator<Item = &'a C> {
            Self::own_code(stages, functions).chain(Self::cpu_resources(resources)
                .flat_map(|image| Self::own_code(&image.stages, &image.functions)))
        }
        pub fn code(&self) -> impl Iterator<Item = &C> {
            Self::image_code(&self.stages, &self.functions, self.resources.as_ref())
        }
        pub fn into_parts(self) -> (ExecutionPlan, Vec<StageCode<C>>, Vec<(String, C)>, Option<crate::resource::Module<C>>) {
            (self.program, self.stages, self.functions, self.resources)
        }

        /// 同一编译映像只改变代码引用的表示；执行布局及入口类别保持。
        pub(crate) fn map_code<D, F: FnMut(C) -> D>(self, code: &mut F) -> ProgramImage<P, D> {
            let stages = self.stages.into_iter()
                .map(|stage| stage.map_code(&mut *code))
                .collect();
            let functions = self.functions.into_iter().map(|(name, value)| (name, code(value))).collect();
            let resources=self.resources.map(|module|crate::resource::Module{
                types:module.types,
                images:module.images.into_iter().map(|image|match image{
                    crate::resource::Image::Cpu(image)=>crate::resource::Image::Cpu(image.map_code(code)),
                    crate::resource::Image::Gpu(image)=>crate::resource::Image::Gpu(image),
                }).collect(),
            });
            ProgramImage { program: self.program, marker: std::marker::PhantomData, stages, functions, resources, module_code: self.module_code }
        }

    }

    #[derive(Clone, Copy)]
    #[repr(transparent)]
    pub(crate) struct ModuleName<'a>(Bytes, PhantomData<&'a str>);

    impl<'a> ModuleName<'a> {
        fn new(value: &'a str) -> Self {
            Self(Bytes::of(value), PhantomData)
        }

        pub(crate) fn as_str(&self) -> &'a str {
            // The original image owns the UTF-8, and B only reorders these views.
            unsafe { self.0.as_str() }
        }
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.names::collect_external_module_names"]
        fn collect_external_module_names(
            local: *const ModuleName<'_>, local_count: usize,
            references: *mut c_void, next: unsafe extern "C" fn(*mut c_void) -> Bytes,
            external: *mut c_void, push: unsafe extern "C" fn(*mut c_void, Bytes),
        );
        #[link_name = "bootstrap.names::order_imports"]
        fn order_imports(names: *mut Bytes, count: u64) -> u64;
    }

    unsafe extern "C" fn next_module_reference<'a, I: Iterator<Item = &'a str>>(source: *mut c_void) -> Bytes {
        let references = unsafe { &mut *source.cast::<I>() };
        references.next().map_or_else(Bytes::default, Bytes::of)
    }

    unsafe extern "C" fn push_module_reference(output: *mut c_void, name: Bytes) {
        let external = unsafe { &mut *output.cast::<Vec<ModuleName<'_>>>() };
        external.push(ModuleName(name, PhantomData));
    }

    fn module_names<'a, R: IntoIterator<Item = &'a str>>(
        local: impl IntoIterator<Item = &'a str>, references: R,
    ) -> (Vec<ModuleName<'a>>, Vec<ModuleName<'a>>) {
        let mut local: Vec<_> = local.into_iter().map(ModuleName::new).collect();
        let defined = unsafe { order_imports(local.as_mut_ptr().cast(), local.len() as u64) };
        local.truncate(defined as usize);

        let mut references = references.into_iter();
        let mut external: Vec<ModuleName<'a>> = Vec::new();
        // B borrows source names for this call; the original image outlives both outputs.
        unsafe {
            collect_external_module_names(local.as_ptr(), local.len(),
                std::ptr::from_mut(&mut references).cast(), next_module_reference::<R::IntoIter>,
                std::ptr::from_mut(&mut external).cast(), push_module_reference);
        }
        let used = unsafe { order_imports(external.as_mut_ptr().cast(), external.len() as u64) };
        external.truncate(used as usize);
        (local, external)
    }

    /// The names borrow existing code. The linker may replace only the assembled module.
    pub(crate) struct ModuleLink<'a> {
        pub(crate) local: Vec<ModuleName<'a>>,
        pub(crate) external: Vec<ModuleName<'a>>,
        pub(crate) types: usize,
        pub(crate) programs: usize,
        pub(crate) output: &'a mut Option<super::ModuleCode>,
    }

    impl<P> ProgramImage<P> {
        pub(crate) fn module_link(&mut self) -> ModuleLink<'_> {
            let resources = self.resources.as_ref();
            let local = self.functions.iter().chain(Self::cpu_resources(resources)
                .flat_map(|image| &image.functions)).map(|(name, _)| name.as_str());
            let references = Self::image_code(&self.stages, &self.functions, resources)
                .flat_map(NativeCode::function_relocations);
            let (local, external) = module_names(local, references);
            let (types, programs) = resources.map_or((0, 0), |module| (module.types.len(), module.images.len()));
            ModuleLink { local, external, types, programs, output: &mut self.module_code }
        }

        #[cfg(feature = "compiler")]
        fn own_code_mut<'a>(stages: &'a mut [StageCode], functions: &'a mut [(String, NativeCode)]) -> impl Iterator<Item = &'a mut NativeCode> {
            stages.iter_mut().flat_map(StageCode::entries_mut).chain(functions.iter_mut().map(|(_, code)| code))
        }

        #[cfg(feature = "compiler")]
        pub(crate) fn code_mut(&mut self) -> impl Iterator<Item = &mut NativeCode> {
            Self::own_code_mut(&mut self.stages, &mut self.functions).chain(self.resources.iter_mut()
                .flat_map(|module| &mut module.images)
                .filter_map(|image| match image { crate::resource::Image::Cpu(image) => Some(image), _ => None })
                .flat_map(|image| Self::own_code_mut(&mut image.stages, &mut image.functions)))
        }
    }

    unsafe extern "C" {
        #[link_name = "codec.module_code_store::module_code_empty"]
        fn module_code_empty() -> *mut c_void;
        #[link_name = "codec.module_code_store::module_code_clone"]
        fn module_code_clone(handle: *mut c_void) -> *mut c_void;
        #[link_name = "codec.module_code_store::module_code_drop"]
        fn module_code_drop(handle: *mut c_void);
        #[link_name = "codec.module_code_store::module_code_eq"]
        fn module_code_eq(left: *mut c_void, right: *mut c_void) -> u32;
        #[link_name = "codec.module_code_store::module_code_section_count"]
        fn module_code_section_count(handle: *mut c_void) -> usize;
    }

    pub struct ModuleCode(NonNull<c_void>);

    unsafe impl Send for ModuleCode {}
    unsafe impl Sync for ModuleCode {}

    impl ModuleCode {
        pub(crate) fn empty() -> Self {
            Self(NonNull::new(unsafe { module_code_empty() }).expect("B module_code_empty returned null"))
        }
        #[cfg(feature = "linker")]
        pub(crate) unsafe fn from_handle(handle: NonNull<c_void>) -> Self {
            Self(handle)
        }
        #[doc(hidden)]
        pub fn handle(&self) -> *mut c_void {
            self.0.as_ptr()
        }
        pub(crate) fn handle_slot(&mut self) -> *mut *mut c_void {
            &raw mut self.0 as *mut *mut c_void
        }
        #[doc(hidden)]
        pub fn section_count(&self) -> usize {
            unsafe { module_code_section_count(self.0.as_ptr()) }
        }
    }

    impl Clone for ModuleCode {
        fn clone(&self) -> Self {
            Self(NonNull::new(unsafe { module_code_clone(self.0.as_ptr()) }).expect("B module_code_clone returned null"))
        }
    }

    impl Drop for ModuleCode {
        fn drop(&mut self) {
            unsafe { module_code_drop(self.0.as_ptr()) };
        }
    }

    impl PartialEq for ModuleCode {
        fn eq(&self, other: &Self) -> bool {
            unsafe { module_code_eq(self.0.as_ptr(), other.0.as_ptr()) != 0 }
        }
    }

    impl Eq for ModuleCode {}

    impl fmt::Debug for ModuleCode {
        fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
            f.debug_struct("ModuleCode").field("sections", &self.section_count()).finish()
        }
    }
}

pub use image::*;

#[allow(dead_code, reason = "The B COFF implementation returns these ABI statuses.")]
#[repr(u32)]
pub(crate) enum CoffRelocationStatus {
    Applied,
    Unsupported,
    OutsideSection,
    OutsideField,
}

impl CoffRelocationStatus {
    pub(crate) fn result(self, kind: u32) -> Result<(), String> {
        match self {
            Self::Applied => Ok(()),
            Self::Unsupported => Err(format!("不支持的 AMD64 重定位类型 {kind}")),
            Self::OutsideSection => Err("COFF 重定位位置越界".into()),
            Self::OutsideField => Err("out of range integral type conversion attempted".into()),
        }
    }
}
#[cfg(feature="compiler")]
pub use x64::*;
#[cfg(feature="compiler")]
pub(crate) use x64::{emit_application, emit_function, TaskEntry, program};

#[cfg(feature = "compiler")]
#[path = "native/instruction_json.rs"]
mod instruction_json;
#[cfg(feature = "compiler")]
pub use instruction_json::{DecodeError, instructions_json};
#[cfg(feature = "compiler")]
#[doc(hidden)]
pub use crate::codec::ArtifactSink;
#[cfg(feature = "compiler")]
pub(crate) use instruction_json::emit as append_instructions;
#[cfg(feature = "compiler")]
#[doc(hidden)]
pub use report::{ImageStage, NativeCodeSource, NativeCodeView, NativeEncoding};

#[cfg(feature = "compiler")]
#[path = "native/facts/material.rs"]
pub(crate) mod material;


// The native writer consumes these views synchronously, while their image stays borrowed.
#[cfg(feature = "compiler")]
mod report {
    use super::*;
    use crate::{TemplateProgram, codec::ArtifactBuffer, ir::ProgramInterface, resource};
    use std::{ffi::c_void, ops::Range, ptr};
    use instruction_json::{Sink, emit};
    use image::BorrowedBytes as Bytes;

    type Addr = *const c_void;
    type Context = *mut c_void;
    type Error = Box<dyn std::error::Error>;
    pub(super) type Result<T> = std::result::Result<T, Error>;
    fn addr<T>(value: &T) -> Addr { ptr::from_ref(value).cast() }
    fn text(value: &str) -> Bytes { Bytes::new(value.as_bytes()) }
    fn report(build: impl FnOnce(Sink) -> Result<()>) -> Result<String> {
        let mut output = ArtifactBuffer::default();
        build(output.sink())?;
        Ok(output.into_text())
    }

    use material::ObservationRange as ImageRange;
    impl ImageRange {
        fn checked(range: Range<usize>) -> Result<Self> {
            if range.start > range.end { return Err("CPU source query range is reversed".into()); }
            Ok(Self { start: range.start, end: range.end, selected: 1 })
        }
    }
    #[repr(C)]
    struct Regions { total: usize, main: usize, tails: Bytes, retained: u32 }
    #[repr(C)]
    pub struct ImageStage { kind: u32, continuation: u32, values: u32, words: usize, source: usize, target: usize,
        first: Addr, second: Addr, third: Addr, initialize: Bytes, stride: usize }
    #[repr(C)]
    struct ImageEmit { context: Context, leaf: unsafe extern "C" fn(Context, u32, Addr, ImageRange, Sink) -> u32 }
    #[repr(C)]
    struct Program { name: Bytes, stages: usize, functions: usize, resources: usize, module: Addr }
    #[repr(C)]
    struct Part { item: Addr, name: Bytes, kind: u32 }
    unsafe extern "C" {
        #[link_name = "bootstrap.artifact_encoding::write_native_source_report"]
        fn write_source(view: Regions, range: ImageRange, sink: Sink, source: Addr,
            origin: unsafe extern "C" fn(Addr, Sink, ImageRange, u32));
        #[link_name = "bootstrap.artifact_encoding::write_native_stage_report"]
        fn write_stage(view: ImageStage, range: ImageRange, sink: Sink, emit: ImageEmit) -> u32;
        #[link_name = "bootstrap.artifact_encoding::write_native_program_report"]
        fn write_program(view: Program, range: ImageRange, sink: Sink, image: Addr,
            part: unsafe extern "C" fn(Addr, u32, usize) -> Part, emit: ImageEmit) -> u32;
        #[link_name = "bootstrap.native_code_bridge::module_code_write_report"]
        fn write_module_report(handle: *mut c_void, sink: Sink, decode_ctx: Context,
            decode_cb: unsafe extern "C" fn(Context, *const u8, usize, usize, usize, usize, Sink) -> u32) -> u32;
        #[link_name = "bootstrap.native_code_bridge::native_code_artifact_view"]
        fn b_artifact_view(owner: Addr) -> NativeCodeView;
        #[link_name = "bootstrap.native_code_bridge::native_code_owner_call_site"]
        fn b_call_site(owner: Addr, index: usize) -> Offset;
        #[link_name = "bootstrap.native_code_bridge::native_code_reloc_row"]
        fn b_reloc_row(handle: Addr, index: usize) -> RelocationRow;
        #[link_name = "bootstrap.native_code_bridge::native_code_owner_reference"]
        fn b_reference_at(owner: Addr, index: usize) -> Reference;
    }

    #[repr(C)]
    pub struct NativeCodeView {
        bytes: Bytes,
        unwind: Bytes,
        tails: Bytes,
        relocations: Bytes,
        function_end: usize,
        stack_bytes: u64,
        calls: usize,
        references: usize,
        has_references: u32,
        retained: u32,
        owner: Addr,
    }

    #[repr(C)]
    struct Offset { value: usize, present: u32 }

    #[repr(C)]
    struct Reference { target: usize, fields: Bytes }

    #[repr(C)]
    pub struct NativeCodeSource {
        context: Context,
        call_site: unsafe extern "C" fn(Addr, usize) -> Offset,
        relocation: unsafe extern "C" fn(Addr, usize) -> RelocationRow,
        reference_at: unsafe extern "C" fn(Addr, usize) -> Reference,
        decode: unsafe extern "C" fn(Context, Addr, Sink, usize, usize, u64) -> u32,
        origin: unsafe extern "C" fn(Addr, Sink, u32),
    }

    impl NativeCodeSource {
        #[doc(hidden)]
        pub fn new(context: *mut Option<Error>) -> Self {
            Self { context: context.cast(), call_site: b_call_site, relocation: b_reloc_row, reference_at: b_reference_at, decode, origin }
        }
    }

    #[repr(u32)]
    pub enum NativeEncoding { Ready, DecodeFailed, InvalidRegion, MissingRegions }

    impl NativeEncoding {
        #[doc(hidden)]
        pub fn result(self, error: Option<Error>) -> Result<()> {
            match self {
                Self::Ready => Ok(()),
                Self::DecodeFailed => Err(error.unwrap_or_else(|| "native image instruction decode did not complete".into())),
                Self::InvalidRegion => Err("native image observation range exceeds emitted bytes".into()),
                Self::MissingRegions => Err("native image observation ranges were not retained".into()),
            }
        }
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.artifact_encoding::write_native_code"]
        fn write_code(code: NativeCodeView, source: NativeCodeSource, ip: u64, sink: Sink) -> NativeEncoding;
    }

    unsafe extern "C" fn decode(error: Context, code: Addr, sink: Sink, start: usize, end: usize, ip: u64) -> u32 {
        match emit(&unsafe { &*code.cast::<NativeCode>() }.bytes()[start..end], ip.wrapping_add(start as u64), sink) {
            Ok(()) => 1,
            Err(decoded) => {
                unsafe { *error.cast::<Option<Error>>() = Some(DecodeError { offset: start + decoded.offset, ip: decoded.ip, reason: decoded.reason }.into()); }
                0
            }
        }
    }

    unsafe extern "C" fn origin(code: Addr, sink: Sink, kind: u32) {
        unsafe { &*code.cast::<NativeCode>() }.write_origin(ImageRange::default(), u32::from(kind == 0), sink);
    }

    impl NativeCode {
        /// # Safety
        /// The original emitted code stays borrowed until the artifact writer returns.
        #[doc(hidden)]
        pub unsafe extern "C" fn artifact_view(owner: Addr) -> NativeCodeView {
            unsafe { b_artifact_view(owner) }
        }
    }

    impl NativeCode {
        /// Borrows original source records for a range relative to byte zero of this code image.
        pub fn source_json(&self, range: Range<usize>) -> Result<String> {
            let range = ImageRange::checked(range)?;
            report(|sink| self.report_into(range, 0, sink))
        }

        /// Observes emitted code using the caller's address for byte zero.
        pub fn code_json(&self, ip: u64) -> Result<String> {
            report(|sink| self.code_json_into(ip, sink))
        }

        #[doc(hidden)]
        pub fn code_json_into(&self, ip: u64, sink: Sink) -> Result<()> {
            let mut error = None;
            let source = NativeCodeSource::new(ptr::from_mut(&mut error));
            unsafe { write_code(Self::artifact_view(addr(self)), source, ip, sink) }.result(error)
        }

        fn report_into(&self, range: ImageRange, ip: u64, sink: Sink) -> Result<()> {
            if range.selected == 0 { return self.code_json_into(ip, sink); }
            unsafe extern "C" fn origin(code: Addr, sink: Sink, range: ImageRange, kind: u32) {
                unsafe { &*code.cast::<NativeCode>() }.write_origin(range, kind, sink);
            }
            let s = self.summary();
            let view = Regions { total: s.bytes.length, main: s.function_end,
                tails: Bytes { data: s.tails.data.cast(), length: s.tails.length },
                retained: s.has_tails };
            unsafe { write_source(view, range, sink, addr(self), origin) };
            Ok(())
        }
    }

    fn emit_image(sink: Sink, build: impl FnOnce(Sink, ImageEmit) -> u32) -> Result<()> {
        unsafe extern "C" fn leaf(output: Context, kind: u32, item: Addr, range: ImageRange, sink: Sink) -> u32 {
            let result = unsafe {
                match kind {
                    0 => (&*item.cast::<NativeCode>()).report_into(range, 0, sink),
                    1 => (&*item.cast::<StageCode>()).report_into(range, sink),
                    2 => (&*item.cast::<ModuleCode>()).report_into(sink),
                    3 => (&*item.cast::<ProgramImage<TemplateProgram>>()).report_into(range, sink),
                    4 => (&*item.cast::<crate::spirv::ProgramImage<TemplateProgram>>())
                        .code_json().map(|value| sink.append(&value)).map_err(Into::into),
                    _ => unreachable!(),
                }
            };
            match result {
                Ok(()) => 1,
                Err(error) => { unsafe { *output.cast::<Option<Error>>() = Some(error) }; 0 }
            }
        }
        let mut error: Option<Error> = None;
        let host = ImageEmit { context: ptr::from_mut(&mut error).cast(), leaf };
        if build(sink, host) != 0 { Ok(()) } else { Err(error.unwrap()) }
    }

    impl StageCode {
        /// Each leaf is observed at its own byte-zero origin.
        pub fn code_json(&self) -> Result<String> { report(|sink| self.report_into(ImageRange::default(), sink)) }

        fn report_into(&self, range: ImageRange, sink: Sink) -> Result<()> {
            emit_image(sink, |sink, host| unsafe { write_stage(self.image_stage(), range, sink, host) })
        }

        #[doc(hidden)]
        pub fn image_stage(&self) -> ImageStage {
            let fields = self.fields();
            let initialize = unsafe { fields.code.initialize.cast::<Vec<NativeCode>>().as_ref() };
            let [first, second, third] = fields.code.entries().map(|entry| entry.cast_const());
            let kind = u32::from(initialize.is_some());
            ImageStage {
                kind, continuation: if kind == 0 { fields.kind } else { 0 },
                values: fields.result, words: fields.words, source: fields.source, target: fields.target,
                first, second, third, initialize: Bytes::new(initialize.map_or(&[], Vec::as_slice)),
                stride: initialize.map_or(0, |_| std::mem::size_of::<NativeCode>()),
            }
        }
    }

    impl<P> ProgramImage<P> {
        /// Observes the current compiler output and its resource images.
        pub fn code_json(&self) -> Result<String> { self.facts_json(None) }
        pub fn source_json(&self, range: Range<usize>) -> Result<String> {
            let range = ImageRange::checked(range)?;
            report(|sink| self.report_into(range, sink))
        }
        pub(crate) fn facts_json(&self, selected: Option<&Range<usize>>) -> Result<String> {
            let range = selected.map_or(Ok(ImageRange::default()), |range| ImageRange::checked(range.clone()))?;
            report(|sink| self.report_into(range, sink))
        }
        fn report_into(&self, range: ImageRange, sink: Sink) -> Result<()> {
            unsafe extern "C" fn part<P>(image: Addr, kind: u32, index: usize) -> Part {
                let image = unsafe { &*image.cast::<ProgramImage<P>>() };
                let (item, name, kind) = match kind {
                    0 => (addr(&image.stages()[index]), "", 1),
                    1 => { let (name, code) = &image.functions()[index]; (addr(code), name.as_str(), 0) },
                    2 => match &image.resources.as_ref().unwrap().images[index] {
                        resource::Image::Cpu(code) => (addr(code), "", 3),
                        resource::Image::Gpu(code) => (addr(code), "", 4),
                    },
                    _ => unreachable!(),
                };
                Part { item, name: text(name), kind }
            }
            let view = Program { name: text(self.program().name()), stages: self.stages().len(),
                functions: self.functions().len(), resources: self.resources.as_ref().map_or(0, |module| module.images.len()),
                module: self.module_code.as_ref().map_or(ptr::null(), addr) };
            emit_image(sink, |sink, host| unsafe { write_program(view, range, sink, addr(self), part::<P>, host) })
        }
    }

    unsafe extern "C" fn decode_module_section(
        error_ctx: Context, bytes: *const u8, length: usize, index: usize, start: usize, end: usize, sink: Sink,
    ) -> u32 {
        let slice = if length == 0 { &[] } else { unsafe { std::slice::from_raw_parts(bytes, length) } };
        match emit(&slice[start..end], start as u64, sink) {
            Ok(()) => 1,
            Err(mut error) => {
                error.offset += start;
                unsafe { *error_ctx.cast::<Option<String>>() = Some(format!("COFF module section {index}: {error}")); }
                0
            }
        }
    }

    impl ModuleCode {
        /// Observes selected COFF sections, with addresses relative to each section.
        pub fn code_json(&self) -> Result<String> { report(|sink| self.report_into(sink)) }

        fn report_into(&self, sink: Sink) -> Result<()> {
            let mut error: Option<String> = None;
            let message = match unsafe { write_module_report(self.handle(), sink, ptr::from_mut(&mut error).cast(), decode_module_section) } {
                0 => return Ok(()),
                1 => return Err(error.unwrap().into()),
                2 => "COFF module x64 .pdata contains an incomplete function record",
                3 => "COFF module .pdata field has multiple relocations",
                4 => "COFF module .pdata target section is outside the section table",
                5 => "COFF module .pdata address is outside its target section",
                6 => "COFF module .pdata function range is reversed",
                7 => "COFF module report range storage allocation failed",
                _ => unreachable!(),
            };
            Err(message.into())
        }
    }
}

// Blink selects and emits x64 instructions, frames and ranges. This host lends the
// current IR and receives the emitted bytes, references and origins into NativeCode.
#[cfg(feature = "compiler")]
#[path = "native"]
mod x64 {
    use crate::ir::*;
    use super::{BufferAddress,NativeCode,ContinuationCode,ProgramImage,RangeResult,SortCode,StageCode};
    pub(crate) mod program {
        //! 完整程序的机器码编译由编译器拥有；执行器只装载已生成的范围与集合入口。
        use super::*;
        use super::super::image::{CpuCodeParts, CpuStageWrite};
        use std::{ffi::c_void, ops::Deref};

        pub fn compile_program<P: Deref<Target = Program>>(program: P) -> Result<ProgramImage<P>, String> {
            crate::Compiler::available().map_err(|error| error.to_string())?.native(program)
        }
        fn compile_stages(
            worker: &crate::compiler::Worker, program: &Program,
        ) -> Result<Vec<(ExecutionStage, StageCode)>, String> {
            if program.target() == crate::ast::Target::Gpu {
                return Err("GPU 专属程序不能提交给 CPU".into());
            }
            crate::parallel::try_map(worker, 0..program.stages().len(), |_| (),
                |_, index| compile_stage(program, index)).map_err(|error| error.to_string())
        }
        fn compile_functions(worker: &crate::compiler::Worker, program: &Program) -> Result<Vec<(String, NativeCode)>, String> {
            crate::parallel::try_map(worker, program.functions.iter(), |_| (), |_, function| {
                super::emit_function(function).map(|code| (function.name.clone(), code))
            }).map_err(|error| error.to_string())
        }
        /// The object's code entries are assigned as the root image is assembled.
        pub(crate) fn compile_linked(
            worker: &crate::compiler::Worker,
            program: &crate::ExecutableProgram,
            mut entry: impl FnMut(Option<&str>, NativeCode) -> usize,
        ) -> Result<ProgramImage<crate::ExecutableProgram, usize>, String> {
            let (layout, stages) = compile_stages(worker, program)?.into_iter()
                .map(|(layout, stage)| (layout, stage.map_code(|code| entry(None, code))))
                .unzip();
            let functions = compile_functions(worker, program)?.into_iter().map(|(name, code)| {
                let index = entry(Some(&name), code);
                (name, index)
            }).collect();
            let (requirements, buffers) = dataflow::image_requirements(program);
            let plan = ExecutionPlan::from_program(program, layout, requirements, buffers);
            Ok(unsafe { ProgramImage::from_compiler_output(plan, stages, functions, None) })
        }

        pub(crate) fn compile_in<P: Deref<Target = Program>>(
            worker: &crate::compiler::Worker, program: P,
        ) -> Result<ProgramImage<P>, String> {
            let (layout, stages) = compile_stages(worker, &program)?.into_iter().unzip();
            let functions = compile_functions(worker, &program)?;
            let resources=program.resources.as_ref().map(|resources|
                crate::resource::compile_image(resources,worker).map_err(|error|error.to_string())).transpose()?;
            let (requirements, buffers) = dataflow::image_requirements(&program);
            let plan = ExecutionPlan::from_program(&program, layout, requirements, buffers);
            Ok(unsafe { ProgramImage::from_compiler_output(plan, stages, functions,resources) })
        }
        impl crate::Compiler {
            /// Generates CPU code for inspection or for a later link step.
            #[doc(hidden)]
            pub fn compile_native<'source>(&self, program: &'source Program) -> Result<ProgramImage<&'source Program>, String> {
                self.execute(|worker| compile_in(worker, program)).map_err(|error| error.to_string())
            }

            pub fn native<P: Deref<Target = Program>>(&self, program: P) -> Result<ProgramImage<P>, String> {
                self.native_with_inputs(program, Vec::new())
            }
            /// 根代码生成后，由原链接器消费实际对象／静态库；提供者源实现不参与本阶段。
            pub fn native_with_inputs<P: Deref<Target = Program>>(
                &self, program: P, inputs: Vec<crate::object::Input>,
            ) -> Result<ProgramImage<P>, String> {
                let source = &*program;
                let mut image = self.compile_native(source)?;
                let root = image.module_link();
                let contracts = crate::linker::bind_root_contracts(&root.external, |name| source.imports.get(name).map(Vec::as_slice))?;
                crate::linker::link_module(root, inputs, std::iter::empty(), contracts)?;
                // The worker compiled the original program borrowed from P.
                Ok(unsafe { image.with_entry_type() })
            }
        }

        // The standalone exports use the same range emission as a complete CPU stage.
        #[repr(u32)]
        #[derive(Clone, Copy)]
        enum LeafEntry {
            SegmentedFinish = 14,
            ScanAdd = 15,
            CompactScatter = 16,
            SortKey = 17,
            SortHistogram = 18,
            SortScatter = 19,
            SortGather = 20,
        }

        #[repr(C)]
        struct RangeSource {
            operation: Node,
            buffers: Span,
            buffer_bytes: u32,
            stride_field: u32,
            ir: dataflow::Host,
        }

        impl RangeSource {
            fn new(program: &Program, operation: Node) -> Self {
                Self {
                    operation,
                    buffers: Span::slice(&program.buffers),
                    buffer_bytes: BUFFER_BYTES,
                    stride_field: BUFFER_STRIDE,
                    ir: dataflow::HOST,
                }
            }
        }

        #[repr(C)]
        struct CustomSource {
            values: *const CustomReduction,
            head: *const u32,
            count_binding: usize,
            count_word: u32,
            counted: u32,
        }

        #[repr(C)]
        struct RangeSink {
            context: *mut c_void,
            leaf: LeafStorage,
            code: CpuCodeParts,
            entry: unsafe extern "C" fn(*mut Option<NativeCode>) -> *mut c_void,
            initialize: unsafe extern "C" fn(*mut c_void) -> *mut c_void,
            map: unsafe extern "C" fn(*mut c_void, *mut Option<NativeCode>) -> u32,
            custom: unsafe extern "C" fn(*mut c_void, CustomSource, structure::Pass, *mut Option<NativeCode>) -> u32,
            stage: CpuStageWrite,
        }

        unsafe extern "C" {
            #[link_name = "bootstrap.x64_instruction::emit_ranges"]
            fn emit_ranges(source: RangeSource, sink: RangeSink);
            #[link_name = "bootstrap.x64_instruction::resolve_custom_range"]
            fn resolve_custom_range(source: RangeSource, pass: structure::Pass) -> CustomSource;
            #[link_name = "bootstrap.x64_instruction::emit_builtin_range"]
            fn emit_builtin_range(source: RangeSource, entry: LeafEntry, key: usize, storage: LeafStorage);
        }

        struct RangeEmission<'a> {
            program: &'a Program,
            index: usize,
            inputs: crate::ir::dataflow::InputFragments,
            reads: crate::ir::dataflow::TileUses,
            tile_layout: crate::ir::dataflow::TileLayout,
            error: Option<&'static str>,
        }

        impl<'a> RangeEmission<'a> {
            fn new(program: &'a Program, index: usize) -> Self {
                let (layout, inputs, reads) = program.stages()[index].tile_layout(false);
                Self {
                    program, index, inputs, reads, tile_layout: layout.words,
                    error: None,
                }
            }

            fn generated(&mut self, destination: &mut Option<NativeCode>, result: Result<NativeCode, &'static str>) -> u32 {
                match result {
                    Ok(code) => { *destination = Some(code); 1 }
                    Err(error) => { self.error = Some(error); 0 }
                }
            }

            fn generate(&mut self, output: *mut StageCode, code: &mut [Option<NativeCode>; 3]) -> Result<(), &'static str> {
                let source = RangeSource::new(self.program, Node::operation(&self.program.stages()[self.index].operation));
                let mut initializers = Vec::new();
                let mut continuation = std::mem::MaybeUninit::uninit();
                let context = std::ptr::from_mut(self);
                let sink = RangeSink {
                    context: context.cast(),
                    leaf: LeafStorage::new(std::ptr::null_mut()),
                    code: CpuCodeParts::new(&mut initializers, code),
                    entry: allocate_range_leaf,
                    initialize: initialize_range_leaf,
                    map: emit_range_map,
                    custom: emit_range_custom,
                    stage: CpuStageWrite::new(output, &mut continuation),
                };
                unsafe { emit_ranges(source, sink) };
                self.error.map_or(Ok(()), Err)
            }

            fn layout(&self) -> ExecutionStage {
                let stage = &self.program.stages()[self.index];
                ExecutionStage::from_stage(stage, dataflow::input_snapshot_words(&self.inputs))
            }
        }

        unsafe extern "C" fn allocate_range_leaf(destination: *mut Option<NativeCode>) -> *mut c_void {
            unsafe { (*destination).insert(NativeCode::for_emission()) }.handle()
        }

        unsafe extern "C" fn initialize_range_leaf(output: *mut c_void) -> *mut c_void {
            let entries = unsafe { &mut *output.cast::<Vec<NativeCode>>() };
            entries.push(NativeCode::for_emission());
            entries.last().unwrap().handle()
        }

        unsafe extern "C" fn emit_range_map(context: *mut c_void, destination: *mut Option<NativeCode>) -> u32 {
            let emission = unsafe { &mut *context.cast::<RangeEmission<'_>>() };
            let code = emit_map(emission.program, emission.index, &emission.inputs, &emission.reads,
                std::mem::take(&mut emission.tile_layout));
            emission.generated(unsafe { &mut *destination }, code)
        }

        impl CustomSource {
            // B selects the actual stage-owned values and optional head field for this synchronous emission.
            unsafe fn emit(self, program: &Program, index: usize, pass: structure::Pass) -> Result<NativeCode, &'static str> {
                let values = unsafe { &*self.values };
                let head = unsafe { self.head.as_ref().copied() };
                let count = (self.counted != 0).then_some(PrefixCount { binding: self.count_binding, word: self.count_word });
                structure::emit_custom(program, index, values, pass, head, count)
            }
        }

        unsafe extern "C" fn emit_range_custom(
            context: *mut c_void, source: CustomSource, pass: structure::Pass, destination: *mut Option<NativeCode>,
        ) -> u32 {
            let emission = unsafe { &mut *context.cast::<RangeEmission<'_>>() };
            let code = unsafe { source.emit(emission.program, emission.index, pass) };
            emission.generated(unsafe { &mut *destination }, code)
        }

        pub(super) fn emit_custom_entry(
            program: &Program, index: usize, pass: structure::Pass, wrong_operation: &'static str,
        ) -> Result<NativeCode, &'static str> {
            let stage = &program.stages()[index];
            let source = RangeSource::new(program, Node::operation(&stage.operation));
            let custom = unsafe { resolve_custom_range(source, pass) };
            if custom.values.is_null() {
                return Err(wrong_operation);
            }
            unsafe { custom.emit(program, index, pass) }
        }

        fn standalone_leaf(program: &Program, operation: Node, entry: LeafEntry, key: usize) -> NativeCode {
            let leaf = NativeCode::for_emission();
            let storage = LeafStorage::new(leaf.handle());
            unsafe { emit_builtin_range(RangeSource::new(program, operation), entry, key, storage) };
            leaf
        }

        pub fn emit_compact_scatter(program: &Program, value: &Compaction) -> NativeCode {
            standalone_leaf(program, Node::compaction(value), LeafEntry::CompactScatter, 0)
        }

        pub fn emit_scan_add(program: &Program, value: &Scan) -> NativeCode {
            standalone_leaf(program, Node::scan(value), LeafEntry::ScanAdd, 0)
        }

        pub fn emit_segmented_reduce_finish(program: &Program, value: &SegmentedReduction) -> NativeCode {
            standalone_leaf(program, Node::segmented(value), LeafEntry::SegmentedFinish, 0)
        }

        pub fn emit_sort_key(program: &Program, value: &Sorting, key: usize) -> NativeCode {
            standalone_leaf(program, Node::sorting(value), LeafEntry::SortKey, key)
        }

        pub fn emit_sort_histogram(program: &Program) -> NativeCode {
            standalone_leaf(program, Node::EMPTY, LeafEntry::SortHistogram, 0)
        }

        pub fn emit_sort_scatter(program: &Program) -> NativeCode {
            standalone_leaf(program, Node::EMPTY, LeafEntry::SortScatter, 0)
        }

        pub fn emit_sort_gather(program: &Program, value: &Sorting) -> NativeCode {
            standalone_leaf(program, Node::sorting(value), LeafEntry::SortGather, 0)
        }

        pub fn emit(program: &Program, index: usize) -> Result<NativeCode, &'static str> {
            let mut emission = RangeEmission::new(program, index);
            let mut code = Default::default();
            emission.generate(std::ptr::null_mut(), &mut code)?;
            let [main, _, _] = code;
            Ok(main.unwrap())
        }

        pub(crate) fn compile_stage(program: &Program, index: usize) -> Result<(ExecutionStage, StageCode), &'static str> {
            let mut emission = RangeEmission::new(program, index);
            let mut code = Default::default();
            let mut stage = std::mem::MaybeUninit::uninit();
            emission.generate(stage.as_mut_ptr(), &mut code)?;
            Ok((emission.layout(), unsafe { stage.assume_init() }))
        }
    }
    pub use program::{compile_program, emit};
    use crate::ir::dataflow::{self, Node, Span};
    use crate::native::{AbiRangeKind, FunctionAbi, ParallelRangePart};
    use std::ffi::c_void;
    use super::x64 as structure;
    pub use program::{
        emit_compact_scatter, emit_scan_add, emit_segmented_reduce_finish, emit_sort_gather,
        emit_sort_histogram, emit_sort_key, emit_sort_scatter,
    };


    // Typed instruction storage lent to the B native read scheduler.
    mod reads {
        use super::*;
        use crate::ir::dataflow::{self, Node, Span};
        use std::{borrow::Cow, ffi::c_void, ptr, slice, vec::IntoIter};

        enum Remaining<'code> {
            Borrowed(slice::Iter<'code, Inst>),
            Owned(IntoIter<Inst>),
        }

        impl<'code> Remaining<'code> {
            fn len(&self) -> usize {
                match self {
                    Self::Borrowed(code) => code.len(),
                    Self::Owned(code) => code.len(),
                }
            }

            fn next(&mut self) -> Option<Cow<'code, Inst>> {
                match self {
                    Self::Borrowed(code) => code.next().map(Cow::Borrowed),
                    Self::Owned(code) => code.next().map(Cow::Owned),
                }
            }
        }

        struct Input<'code, 'schedule> {
            remaining: Remaining<'code>,
            current: Option<Cow<'code, Inst>>,
            expanded: IntoIter<Inst>,
            registers: &'schedule mut Cow<'code, [Scalar]>,
            writes: &'schedule [usize],
        }

        #[repr(C)]
        struct ReadPhases {
            ends: Span,
            instructions: usize,
            registers: usize,
        }

        #[repr(C)]
        #[derive(Clone, Copy)]
        struct Host {
            ir: dataflow::Host,
            slot_offset: usize,
            slot_stride: usize,
            math_outgoing: unsafe extern "C" fn(u32) -> u64,
            next: unsafe extern "C" fn(*mut Input<'_, '_>, usize) -> Node,
            sample: unsafe extern "C" fn(*mut Input<'_, '_>, dataflow::View) -> usize,
            children: unsafe extern "C" fn(*mut Input<'_, '_>, *mut c_void, ReadChildren) -> Node,
            save: unsafe extern "C" fn(*mut Input<'_, '_>, *mut c_void),
            queued: unsafe extern "C" fn(*const c_void) -> Node,
            emit: unsafe extern "C" fn(*mut Vec<Inst>, *mut c_void, bool),
            append: unsafe extern "C" fn(*mut Input<'_, '_>, *mut Vec<Inst>, bool),
            materialize_prefix: unsafe extern "C" fn(*mut Vec<Inst>, Span, usize),
        }

        unsafe extern "C" {
            #[link_name = "bootstrap.x64_instruction::scalar_math_outgoing"]
            fn scalar_math_outgoing(operation: u32) -> u64;
            #[link_name = "bootstrap.x64_instruction::texture_sample_ir"]
            fn texture_sample_ir(coordinate: Span, lod: Reg, result: Span, first_register: usize, host: SampleHost) -> usize;
            #[link_name = "bootstrap.ir_reads::place_read_children"]
            fn place_read_children(context: *mut c_void, scratch: *mut c_void, children: ReadChildren,
                output: ReadChildBlocks) -> bool;
            #[link_name = "bootstrap.ir_reads::place_reads"]
            fn place_reads(input: *mut c_void, pending: *mut Vec<Inst>, original: Span,
                writes: Span, phases: ReadPhases, host: Host) -> bool;
            #[link_name = "bootstrap.ir_reads::place_read_block"]
            fn place_read_block(input: *mut c_void, pending: *mut Vec<Inst>, original: Span,
                scratch: *mut c_void, writes: Span, host: Host) -> bool;
        }

        unsafe extern "C" fn next(input: *mut Input<'_, '_>, tail: usize) -> Node {
            let input = unsafe { &mut *input };
            input.current = input.expanded.next().map(Cow::Owned).or_else(|| {
                if input.remaining.len() == tail { None } else { input.remaining.next() }
            });
            input.current.as_deref().map_or(Node::EMPTY, Node::instruction)
        }

        #[repr(C)]
        struct SampleHost {
            context: *mut c_void,
            blocks: Span,
            scratch: *mut InstKind,
            block_bytes: usize,
            texture_bytes: usize,
            register_bytes: usize,
            register: unsafe extern "C" fn(*mut c_void, Scalar),
            emit: unsafe extern "C" fn(*mut c_void, *mut Vec<Inst>, *mut InstKind),
            texture: unsafe extern "C" fn(*mut c_void, *mut TextureSource),
            copy_registers: unsafe extern "C" fn(*mut Vec<Reg>, *const Reg, usize),
            append: unsafe extern "C" fn(*mut Vec<Inst>, *mut Vec<Inst>),
            take: unsafe extern "C" fn(*mut c_void, *mut c_void),
        }

        struct SampleWriter<'a> {
            registers: &'a mut Vec<Scalar>,
            origin: std::sync::Arc<GeneratedOrigin>,
            texture: TextureSource,
        }

        unsafe extern "C" fn sample_register(context: *mut c_void, scalar: Scalar) {
            unsafe { &mut *context.cast::<SampleWriter<'_>>() }.registers.push(scalar);
        }

        unsafe extern "C" fn sample_emit(context: *mut c_void, output: *mut Vec<Inst>, raw: *mut InstKind) {
            let origin = &unsafe { &*context.cast::<SampleWriter<'_>>() }.origin;
            unsafe { &mut *output }.push(Inst::generated(unsafe { raw.read() }, origin.clone()));
        }

        unsafe extern "C" fn sample_texture(context: *mut c_void, output: *mut TextureSource) {
            unsafe { output.write((*context.cast::<SampleWriter<'_>>()).texture) };
        }

        unsafe extern "C" fn copy_registers(output: *mut Vec<Reg>, source: *const Reg, count: usize) {
            unsafe { output.write(slice::from_raw_parts(source, count).to_vec()) };
        }

        unsafe extern "C" fn append_block(output: *mut Vec<Inst>, source: *mut Vec<Inst>) {
            unsafe { &mut *output }.append(unsafe { &mut *source });
        }

        unsafe extern "C" fn sample(input: *mut Input<'_, '_>, view: dataflow::View) -> usize {
            let input = unsafe { &mut *input };
            let source = unsafe { input.current.as_deref().unwrap_unchecked() };
            let sample = OperationOrigin::from_instruction(source);
            let texture = unsafe { *view.left_as::<TextureSource>() };
            let origin = std::sync::Arc::new(GeneratedOrigin {
                reason: GenerationReason::CpuTextureSample,
                trigger: Some(GenerationAnchor::CpuTextureSample { sample }),
            });
            let mut blocks: [Vec<Inst>; 10] = std::array::from_fn(|_| Vec::new());
            let registers = input.registers.to_mut();
            let first = registers.len();
            let mut writer = SampleWriter { registers, origin, texture };
            let mut instruction = std::mem::MaybeUninit::<InstKind>::uninit();
            let host = SampleHost {
                context: ptr::from_mut(&mut writer).cast(),
                blocks: Span::mutable(&mut blocks),
                scratch: instruction.as_mut_ptr(),
                block_bytes: std::mem::size_of::<Vec<Inst>>(),
                texture_bytes: std::mem::size_of::<TextureSource>(),
                register_bytes: std::mem::size_of::<Vec<Reg>>(),
                register: sample_register, emit: sample_emit, texture: sample_texture,
                copy_registers, append: append_block, take: dataflow::take_block,
            };
            let count = unsafe { texture_sample_ir(view.second, view.a, view.first, first, host) };
            input.current = None;
            let [output, ..] = blocks;
            input.expanded = output.into_iter();
            count
        }

        #[repr(C)]
        #[derive(Clone, Copy)]
        struct ReadChildren {
            tag: u32,
            test: Reg,
            first: Span,
            second: Span,
        }

        #[repr(C)]
        struct ReadChildBlocks {
            instruction: *mut InstKind,
            first: *mut Vec<Inst>,
            second: *mut Vec<Inst>,
            bytes: usize,
            take: unsafe extern "C" fn(*mut c_void, *mut c_void),
            place: unsafe extern "C" fn(*mut c_void, *mut c_void, usize, Span, *mut Vec<Inst>) -> bool,
            materialize: unsafe extern "C" fn(*mut Vec<Inst>, Span),
        }

        struct ReadChildState<'a, 'code> {
            registers: &'a mut Cow<'code, [Scalar]>,
            writes: &'a [usize],
            original: Cow<'code, Inst>,
        }

        unsafe extern "C" fn place_child(
            context: *mut c_void, scratch: *mut c_void, offset: usize, original: Span, output: *mut Vec<Inst>,
        ) -> bool {
            let state = unsafe { &mut *context.cast::<ReadChildState<'_, '_>>() };
            let code = match &mut state.original {
                Cow::Borrowed(_) => Cow::Borrowed(unsafe { original.as_slice::<Inst>() }),
                Cow::Owned(inst) => {
                    let body = unsafe { &mut *ptr::from_mut(&mut inst.kind).byte_add(offset).cast::<Vec<Inst>>() };
                    Cow::Owned(std::mem::take(body))
                }
            };
            let placed = place_block(code, state.registers, state.writes, |input, pending, original, writes| unsafe {
                place_read_block(input.cast(), pending, original, scratch, writes, HOST)
            });
            if let Cow::Owned(code) = placed {
                unsafe { *output = code };
                true
            } else {
                false
            }
        }

        unsafe extern "C" fn materialize_child(output: *mut Vec<Inst>, original: Span) {
            unsafe { &mut *output }.extend_from_slice(unsafe { original.as_slice::<Inst>() });
        }

        unsafe extern "C" fn children(input: *mut Input<'_, '_>, scratch: *mut c_void, view: ReadChildren) -> Node {
            let input = unsafe { &mut *input };
            let mut state = ReadChildState {
                original: unsafe { input.current.take().unwrap_unchecked() },
                registers: input.registers,
                writes: input.writes,
            };
            let mut first = Vec::new();
            let mut second = Vec::new();
            let mut kind = std::mem::MaybeUninit::<InstKind>::uninit();
            let output = ReadChildBlocks {
                instruction: kind.as_mut_ptr(), first: &mut first, second: &mut second,
                bytes: size_of::<Vec<Inst>>(), take: dataflow::take_block,
                place: place_child, materialize: materialize_child,
            };
            let changed = unsafe { place_read_children(ptr::from_mut(&mut state).cast(), scratch, view, output) };
            let mut inst = state.original;
            if changed {
                let kind = unsafe { kind.assume_init() };
                inst = Cow::Owned(match inst {
                    Cow::Borrowed(original) => Inst {
                        kind,
                        float_preserve: original.float_preserve,
                        source_site: original.source_site.clone(),
                        generated_origin: original.generated_origin.clone(),
                    },
                    Cow::Owned(mut original) => {
                        original.kind = kind;
                        original
                    }
                });
            }
            Node::instruction(input.current.insert(inst))
        }

        // The B scheduler owns the storage and initializes a row before making it live.
        // It may relocate a row between calls. Views borrow the payload only until emission.
        unsafe extern "C" fn save<'code>(input: *mut Input<'code, '_>, row: *mut c_void) {
            let instruction = unsafe { (&mut *input).current.take().unwrap_unchecked() };
            unsafe { row.cast::<Cow<'code, Inst>>().write(instruction) };
        }

        unsafe extern "C" fn queued(row: *const c_void) -> Node {
            let instruction = unsafe { &*row.cast::<Cow<'_, Inst>>() };
            Node::instruction(instruction)
        }

        unsafe extern "C" fn emit(output: *mut Vec<Inst>, row: *mut c_void, owned: bool) {
            let instruction = unsafe { row.cast::<Cow<'_, Inst>>().read() };
            if owned { unsafe { &mut *output }.push(instruction.into_owned()); }
        }

        unsafe extern "C" fn append(input: *mut Input<'_, '_>, output: *mut Vec<Inst>, owned: bool) {
            let instruction = unsafe { (&mut *input).current.take().unwrap_unchecked() };
            if owned { unsafe { &mut *output }.push(instruction.into_owned()); }
        }

        unsafe extern "C" fn materialize_prefix(output: *mut Vec<Inst>, original: Span, count: usize) {
            let prefix = &unsafe { original.as_slice::<Inst>() }[..count];
            unsafe { &mut *output }.extend_from_slice(prefix);
        }

        type ReadSlot = Cow<'static, Inst>;
        // Win64 HeapAlloc and HeapReAlloc return 16-byte aligned storage.
        const _: () = assert!(align_of::<ReadSlot>() <= 16);
        const SLOT_OFFSET: usize = align_of::<ReadSlot>();

        const HOST: Host = Host {
            ir: dataflow::HOST,
            slot_offset: SLOT_OFFSET,
            slot_stride: SLOT_OFFSET + size_of::<ReadSlot>(),
            math_outgoing: scalar_math_outgoing,
            next, sample, children, save, queued, emit, append, materialize_prefix,
        };

        pub(super) fn place<'code>(
            code: &'code [Inst], registers: &'code [Scalar], writes: &[usize],
        ) -> (Cow<'code, [Inst]>, Cow<'code, [Scalar]>) {
            let mut registers = Cow::Borrowed(registers);
            let code = place_outer(Cow::Borrowed(code), &mut registers, writes, &mut []);
            (code, registers)
        }

        pub(super) fn place_phases(
            code: &mut Vec<Inst>, registers: &mut Vec<Scalar>, writes: &[usize], phase_ends: &mut [usize],
        ) {
            let mut scalars = Cow::Owned(std::mem::take(registers));
            *code = place_outer(Cow::Owned(std::mem::take(code)), &mut scalars, writes, phase_ends).into_owned();
            *registers = scalars.into_owned();
        }

        fn place_outer<'code>(
            code: Cow<'code, [Inst]>, registers: &mut Cow<'code, [Scalar]>, writes: &[usize], phase_ends: &mut [usize],
        ) -> Cow<'code, [Inst]> {
            let phases = ReadPhases {
                ends: Span::mutable(phase_ends), instructions: code.len(), registers: registers.len(),
            };
            place_block(code, registers, writes, |input, pending, original, writes| unsafe {
                place_reads(input.cast(), pending, original, writes, phases, HOST)
            })
        }

        fn place_block<'code>(
            code: Cow<'code, [Inst]>, registers: &mut Cow<'code, [Scalar]>, writes: &[usize],
            schedule: impl FnOnce(*mut Input<'code, '_>, *mut Vec<Inst>, Span, Span) -> bool,
        ) -> Cow<'code, [Inst]> {
            let (remaining, original) = match code {
                Cow::Borrowed(code) => (Remaining::Borrowed(code.iter()), Some(code)),
                Cow::Owned(code) => (Remaining::Owned(code.into_iter()), None),
            };
            let mut input = Input {
                remaining, current: None, expanded: Vec::new().into_iter(), registers, writes,
            };
            let mut output = Vec::new();
            let source = original.map_or(Span::EMPTY, Span::slice);
            if schedule(ptr::from_mut(&mut input), &mut output, source, Span::slice(writes)) {
                Cow::Owned(output)
            } else {
                // An unchanged block has the same complete borrowed instruction sequence.
                Cow::Borrowed(unsafe { original.unwrap_unchecked() })
            }
        }
    }

    const BUFFER_BYTES: u32 = std::mem::size_of::<BufferAddress>() as u32;
    const BUFFER_STRIDE: u32 = std::mem::offset_of!(BufferAddress, stride) as u32;

    #[repr(C)]
    struct UnwindOperation {
        offset: u8,
        reg: u8,
        kind: u16,
        amount: u32,
    }

    #[repr(C)]
    struct FrameOutput {
        code: *mut u8,
        operations: *mut UnwindOperation,
    }

    #[repr(C)]
    struct FrameEntry {
        length: usize,
        probe_field: usize,
        operations: usize,
        prolog: u8,
    }

    #[repr(C)]
    struct RangeFrameHost {
        reserve: unsafe extern "C" fn(*mut std::ffi::c_void, usize, usize) -> FrameOutput,
        publish: unsafe extern "C" fn(*mut std::ffi::c_void, FrameEntry),
    }

    #[repr(C)]
    #[derive(Default)]
    struct LiteralUses {
        data: *mut std::ffi::c_void,
        count: usize,
        capacity: usize,
    }

    impl Drop for LiteralUses {
        fn drop(&mut self) {
            unsafe { release_literal_uses(self) }
        }
    }

    #[repr(C)]
    struct TailStorage {
        image: *mut u8,
        regions: *mut c_void,
        unwind: *mut u8,
    }

    #[repr(C)]
    struct TailReferenceOutput {
        fields: *mut usize,
        entry: *mut c_void,
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct TailReferenceHost {
        reserve: unsafe extern "C" fn(*mut c_void, usize, usize) -> TailReferenceOutput,
        publish: unsafe extern "C" fn(*mut c_void, usize),
    }

    #[repr(C)]
    struct TailHost {
        reserve: unsafe extern "C" fn(*mut c_void, usize, usize, usize, usize) -> TailStorage,
        complete: unsafe extern "C" fn(*mut c_void, CodeTail),
        references: TailReferenceHost,
    }

    #[repr(C)]
    struct CodeTail {
        end: usize,
        region_count: usize,
        unwind_bytes: usize,
        function_end: usize,
        stack_bytes: u32,
    }

    #[repr(C)]
    struct CollectiveLeafOutput {
        image: *mut u8,
        unwind: *mut u8,
        regions: *mut c_void,
    }

    unsafe extern "C" {
        #[link_name = "codec.native_code_store::native_code_reserve_tail"]
        fn native_code_reserve_tail(handle: *mut c_void, bytes: usize, regions: usize, refs: usize, unwind: usize) -> TailStorage;
        #[link_name = "codec.native_code_store::native_code_reserve_tail_fields"]
        fn native_code_reserve_tail_fields(handle: *mut c_void, target: usize, count: usize) -> TailReferenceOutput;
        #[link_name = "codec.native_code_store::native_code_publish_tail_ref"]
        fn native_code_publish_tail_ref(handle: *mut c_void, count: usize);
        #[link_name = "codec.native_code_store::native_code_complete_tail"]
        fn native_code_complete_tail(handle: *mut c_void, facts: CodeTail);
        #[link_name = "codec.native_code_store::native_code_reserve_leaf"]
        fn native_code_reserve_leaf(handle: *mut c_void, bytes: usize, regions: usize) -> CollectiveLeafOutput;
        #[link_name = "codec.native_code_store::native_code_reserve_bytes"]
        fn native_code_reserve_bytes(handle: *mut c_void, extra: usize) -> NativeCodeBuffer;
        #[link_name = "codec.native_code_store::native_code_commit_bytes"]
        fn native_code_commit_bytes(handle: *mut c_void, new_len: usize);
        #[link_name = "codec.native_code_store::native_code_push_reloc"]
        fn native_code_push_reloc(
            handle: *mut c_void, offset: usize, kind: u32, scalar: u32,
            first_data: *const u8, first_len: usize, second_data: *const u8, second_len: usize,
        );
        #[link_name = "codec.native_code_store::native_code_push_call"]
        fn native_code_push_call(handle: *mut c_void, offset: usize, direct: u32);
        #[link_name = "bootstrap.x64_instruction::release_literal_uses"]
        fn release_literal_uses(uses: &LiteralUses);
        #[link_name = "bootstrap.x64_instruction::finish_tail"]
        fn finish_tail(end: usize, stack_bytes: u32, probe: usize, literals: &LiteralUses, operations: Span, prolog: u8,
            context: *mut c_void, host: TailHost);
        #[link_name = "bootstrap.native_entries::emit_map_entry"]
        fn emit_map_entry(input: MapRangeInput, host: MapRangeHost, source: MapEntrySource) -> RangeBodyProduct;
    }

    const TAIL_REFERENCE_HOST: TailReferenceHost = TailReferenceHost {
        reserve: native_code_reserve_tail_fields,
        publish: native_code_publish_tail_ref,
    };

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct LeafStorage {
        context: *mut c_void,
        reserve: unsafe extern "C" fn(*mut c_void, usize, usize) -> CollectiveLeafOutput,
        complete: unsafe extern "C" fn(*mut c_void, CodeTail),
        references: TailReferenceHost,
    }

    impl LeafStorage {
        fn new(context: *mut c_void) -> Self {
            Self { context, reserve: native_code_reserve_leaf, complete: native_code_complete_tail, references: TAIL_REFERENCE_HOST }
        }
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct ColorLayout { end: u64, gpr: u32, xmm: u32 }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct ColorPositions { rows: Span, registers: usize }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct SavedLayout { gpr_base: u64, xmm_base: u64, gpr: u32, xmm: u32 }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct FrameSaveLayout { saved: SavedLayout, count: usize, end: u64 }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct ScalarValueHost {
        ir: dataflow::Host,
        positions: ColorPositions,
        registers: *const Scalar,
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct TileSlots { tiles: Span, placed: Span }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct IndexedAddressHost {
        values: ScalarValueHost,
        tiles: TileSlots,
        buffer_bytes: u32,
        stride_field: u32,
        workgroup: u32,
    }

    #[repr(C)]
    struct GraphRequest {
        code: Span,
        registers: Span,
        local_slots: usize,
        locals: *mut std::ffi::c_void,
        live: *mut PrivateSlots,
        empty: *const PrivateSlots,
    }

    #[repr(C)]
    struct GraphHost {
        ir: dataflow::Host,
        next_local: unsafe extern "C" fn(*mut std::ffi::c_void) -> Span,
    }

    #[repr(C)]
    struct LocalLayout { offsets: Span, size: u32, alignment: u32 }

    #[repr(C)]
    struct EntryFrameSource {
        request: *const GraphRequest,
        graph: GraphHost,
        locals: *const std::ffi::c_void,
        local_layout: unsafe extern "C" fn(*const std::ffi::c_void, usize) -> LocalLayout,
        tiles: Span,
        shared: Span,
        workgroup: u32,
        buffer_bytes: u32,
        stride_field: u32,
    }

    #[repr(C)]
    struct TileEntryPhases {
        count: usize,
        context: *const std::ffi::c_void,
        live: unsafe extern "C" fn(*const std::ffi::c_void, usize) -> Span,
        scalar: unsafe extern "C" fn(*const std::ffi::c_void, PrivateSlot) -> Scalar,
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct EntryFrame {
        graph: *mut std::ffi::c_void,
        scalar: ColorLayout,
        storage: FrameSaveLayout,
        data_end: u64,
        private_slots: Span,
        addresses: IndexedAddressHost,
        uses_r15: u32,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.native_entries::prepare_scalar_frame"]
        fn prepare_scalar_frame(source: EntryFrameSource, inputs: Span, outputs: Span) -> EntryFrame;
        #[link_name = "bootstrap.native_entries::prepare_map_frame"]
        fn prepare_map_frame(source: EntryFrameSource, tile_scope: u32, phases: TileEntryPhases) -> EntryFrame;
        #[link_name = "bootstrap.native_entries::release_entry_frame"]
        fn release_entry_frame(frame: EntryFrame);
    }

    unsafe extern "C" fn next_graph_local(context: *mut std::ffi::c_void) -> Span {
        let types = unsafe { &mut *context.cast::<std::collections::btree_map::Values<'_, usize, Ty>>() };
        types.next().map_or(Span::EMPTY, |ty| Span::field(&ty.components, |component| &component.0))
    }

    unsafe extern "C" fn local_layout(locals: *const std::ffi::c_void, end: usize) -> LocalLayout {
        let declarations = unsafe { &*locals.cast::<std::collections::BTreeMap<usize, Ty>>() };
        let ty = &declarations[&end];
        LocalLayout { offsets: Span::field(&ty.components, |component| &component.1),
            size: ty.size, alignment: ty.align }
    }

    struct TileFacts<'a, 'code> {
        registers: &'a [Scalar],
        locals: &'a std::collections::BTreeMap<usize, Ty>,
        phases: &'a TilePhases<'code>,
    }

    unsafe extern "C" fn tile_frame_live(context: *const std::ffi::c_void, phase: usize) -> Span {
        let facts = unsafe { &*context.cast::<TileFacts<'_, '_>>() };
        facts.phases.phase(phase).live_in
    }

    unsafe extern "C" fn tile_frame_scalar(context: *const std::ffi::c_void, key: PrivateSlot) -> Scalar {
        let facts = unsafe { &*context.cast::<TileFacts<'_, '_>>() };
        *key.scalar(facts.registers, facts.locals)
    }

    struct NativeFrame<'a> {
        result: EntryFrame,
        _tile_shared: dataflow::TileLayout,
        borrowed: std::marker::PhantomData<(&'a [Scalar], &'a [Tile])>,
    }

    impl<'a> NativeFrame<'a> {
        fn prepare(
            code: Span, registers: Span, ir: dataflow::Host, locals: &std::collections::BTreeMap<usize, Ty>,
            live: &mut PrivateSlots, tiles: &'a [Tile], workgroup: u32, mut shared: dataflow::TileLayout,
            produce: impl FnOnce(EntryFrameSource) -> EntryFrame,
        ) -> Self {
            let mut types = locals.values();
            let empty = PrivateSlots::default();
            let request = GraphRequest {
                code, registers,
                local_slots: locals.last_key_value().map_or(0, |(&end, _)| end),
                locals: std::ptr::from_mut(&mut types).cast(), live, empty: &empty,
            };
            let source = EntryFrameSource {
                request: &request,
                graph: GraphHost { ir, next_local: next_graph_local },
                locals: std::ptr::from_ref(locals).cast(), local_layout,
                tiles: Span::slice(tiles), shared: Span::mutable(&mut shared), workgroup,
                buffer_bytes: BUFFER_BYTES, stride_field: BUFFER_STRIDE,
            };
            let result = produce(source);
            Self { result, _tile_shared: shared, borrowed: std::marker::PhantomData }
        }

        fn scalar(
            code: Span, registers: Span, ir: dataflow::Host, locals: &std::collections::BTreeMap<usize, Ty>,
            mut live: PrivateSlots, inputs: Span, outputs: Span,
        ) -> Self {
            Self::prepare(code, registers, ir, locals, &mut live, &[], Stage::DEFAULT_WORKGROUP_WIDTH, Default::default(),
                |source| unsafe { prepare_scalar_frame(source, inputs, outputs) })
        }

        fn take_graph(&mut self) -> *mut std::ffi::c_void {
            std::mem::replace(&mut self.result.graph, std::ptr::null_mut())
        }
    }

    impl Drop for NativeFrame<'_> {
        fn drop(&mut self) {
            unsafe { release_entry_frame(self.result) };
        }
    }

    struct Emitter<'a> {
        tile_reads: Span,
        native: NativeCode,
        unwind: Vec<UnwindOperation>,
        prolog: u8,
        probe: usize,
        operation_ranges: Vec<super::OperationRange>,
        function_abi: Option<super::FunctionAbi>,
        literals: LiteralUses,
        range_origin: OperationOrigin,
        buffer_count: usize,
        textures: &'a [TextureBinding],
        frame: NativeFrame<'a>,
    }
    impl<'a> Emitter<'a> {
        fn entry(frame: NativeFrame<'a>, function_abi: Option<super::FunctionAbi>,
            textures: &'a [TextureBinding], buffer_count: usize) -> Self {
            Self {
                native: NativeCode::for_emission(),
                unwind: Vec::new(), prolog: 0, probe: 0, literals: LiteralUses::default(),
                operation_ranges: Vec::new(), function_abi, frame,
                tile_reads: Span::EMPTY, range_origin: OperationOrigin::default(), buffer_count, textures,
            }
        }

        // Literal bytes belong to this code image, after all returning instructions
        // and any local helpers. Their references move with the same image.
        fn finish(mut self, stack_bytes: u32) -> NativeCode {
            let end = self.native.summary().bytes.length;
            unsafe {
                finish_tail(end, stack_bytes, self.probe, &self.literals, Span::slice(&self.unwind),
                    self.prolog, self.native.handle(),
                    TailHost { reserve: native_code_reserve_tail, complete: native_code_complete_tail, references: TAIL_REFERENCE_HOST });
            }
            self.native.set_emitted(self.operation_ranges, self.function_abi);
            self.native
        }
        fn reserve_frame(&mut self, code_bytes: usize, operations: usize) -> FrameOutput {
            let buf = unsafe { native_code_reserve_bytes(self.native.handle(), code_bytes) };
            self.unwind.reserve(operations);
            FrameOutput {
                code: buf.image, operations: self.unwind.as_mut_ptr(),
            }
        }
        unsafe fn publish_frame(&mut self, entry: FrameEntry) {
            unsafe {
                native_code_commit_bytes(self.native.handle(), entry.length);
                self.unwind.set_len(entry.operations);
            }
            self.probe = entry.probe_field;
            self.prolog = entry.prolog;
        }
        fn record_abi_range(&mut self, range: std::ops::Range<usize>, kind: super::AbiRangeKind) {
            if let Some(abi) = &mut self.function_abi {
                abi.ranges.push(super::AbiRange { start: range.start, end: range.end, kind });
            }
        }
        fn parallel_abi_range(&mut self, range: std::ops::Range<usize>, part: super::ParallelRangePart) {
            self.record_abi_range(range, super::AbiRangeKind::ParallelRange { part, origin: self.range_origin.clone() });
        }
    }
    /// 所有范围共用RangeEntry：buffers、uniforms、end、begin、output，返回执行状态。
    /// 算法输出（包括计数）只写第五参数，map及无摘要续阶段不读取该指针。
    #[repr(C)]
    struct MapRangeInput {
        code: Span,
        inputs: Span,
        phase_count: usize,
        binding: usize,
        word: u32,
        selected: u32,
        tile_scope: u32,
        storage: FrameSaveLayout,
        data_end: u64,
    }

    #[repr(C)]
    struct MapEntrySource {
        graph: Slot,
        scalar: ColorLayout,
        strides: Span,
        written: Span,
    }

    #[repr(C)]
    pub(super) struct NativeCodeBuffer { image: *mut u8, end: usize }

    #[repr(C)]
    struct RangeBodyProduct {
        stack_bytes: u32,
        status: ScalarBodyStatus,
        oversized: u32,
    }

    impl RangeBodyProduct {
        fn finish(self, emitter: Emitter<'_>, oversized: &'static str) -> Result<NativeCode, &'static str> {
            if self.oversized != 0 {
                return Err(oversized);
            }
            self.status.result()?;
            Ok(emitter.finish(self.stack_bytes))
        }
    }

    #[repr(C)]
    struct MapRangeHost {
        emitter: Slot,
        plan: *const std::ffi::c_void,
        frame: RangeFrameHost,
        scalar: ScalarHost,
        phase: unsafe extern "C" fn(*const std::ffi::c_void, usize) -> TilePhase,
    }

    const RANGE_FRAME_HOST: RangeFrameHost = RangeFrameHost {
        reserve: reserve_range_frame,
        publish: publish_range_frame,
    };

    unsafe extern "C" fn reserve_range_frame(slot: Slot, code_bytes: usize, operations: usize) -> FrameOutput {
        unsafe { &mut *slot.cast::<Emitter<'_>>() }.reserve_frame(code_bytes, operations)
    }

    unsafe extern "C" fn publish_range_frame(slot: Slot, entry: FrameEntry) {
        unsafe { (&mut *slot.cast::<Emitter<'_>>()).publish_frame(entry) };
    }

    impl Emitter<'_> {
        pub(super) fn reserve_native_code(&mut self, count: usize) -> NativeCodeBuffer {
            unsafe { native_code_reserve_bytes(self.native.handle(), count) }
        }

        pub(super) unsafe fn commit_native_code(&mut self, end: usize) {
            unsafe { native_code_commit_bytes(self.native.handle(), end) };
        }
    }

    unsafe extern "C" fn map_range_phase(plan: *const c_void, index: usize) -> TilePhase {
        unsafe { &*plan.cast::<TilePhases<'_>>() }.phase(index)
    }

    fn emit_map(
        program: &Program, index: usize, inputs: &crate::ir::dataflow::InputFragments,
        reads: &[crate::ir::dataflow::TileUse], layout: crate::ir::dataflow::TileLayout,
    ) -> Result<NativeCode, &'static str> {
        let stage = &program.stages[index];
        let (code, registers) = reads::place(&stage.code, &stage.registers, &stage.writes);
        let tile_width = stage.tile_workgroup_width_for(&code);
        let tile_scope = tile_width.is_some();
        let workgroup = tile_width.unwrap_or(Stage::DEFAULT_WORKGROUP_WIDTH);
        let phases = if tile_scope { TilePhases::from_code(&code) } else { TilePhases::empty() };
        let mut live = PrivateSlots::default();
        let facts = TileFacts { registers: &registers, locals: &stage.locals, phases: &phases };
        let frame = NativeFrame::prepare(Span::slice(&code), Span::slice(&registers), dataflow::HOST,
            &stage.locals, &mut live, &stage.tiles, workgroup, layout,
            |source| unsafe {
                prepare_map_frame(source, u32::from(tile_scope), TileEntryPhases {
                    count: phases.len(), context: std::ptr::from_ref(&facts).cast(),
                    live: tile_frame_live, scalar: tile_frame_scalar,
                })
            });
        let abi = FunctionAbi { definition: None, instance: None, ranges: Vec::new() };
        let mut e = Emitter::entry(frame, Some(abi), &program.textures, program.buffers.len());
        e.tile_reads = Span::slice(reads);
        e.range_origin = OperationOrigin {
            source_site: stage.operation_source.clone(),
            generated_origin: stage.generated_origin.clone(),
        };
        let (binding, word, selected) = stage.selection.map_or((0, 0, 0), |selection| {
            (selection.binding, selection.word, 1)
        });
        let input = MapRangeInput {
            code: Span::slice(&code),
            inputs: Span::slice(inputs),
            phase_count: phases.len(),
            binding, word, selected, tile_scope: u32::from(tile_scope),
            storage: e.frame.result.storage, data_end: e.frame.result.data_end,
        };
        let graph = e.frame.take_graph();
        let emitter = std::ptr::from_mut(&mut e).cast();
        let emitted = unsafe {
            emit_map_entry(input, MapRangeHost {
                emitter,
                plan: std::ptr::from_ref(&phases).cast(),
                frame: RANGE_FRAME_HOST,
                scalar: ScalarHost::new(emitter),
                phase: map_range_phase,
            }, MapEntrySource {
                graph,
                scalar: e.frame.result.scalar,
                strides: Span::field(&program.buffers, |buffer| &buffer.stride),
                written: Span::slice(&stage.writes),
            })
        };
        emitted.finish(e, "原生 tile 栈帧超过 x64 范围函数 ABI")
    }

    type Slot = *mut c_void;

    unsafe fn emitter<'a, 'b>(slot: Slot) -> &'a mut Emitter<'b> {
        unsafe { &mut *slot.cast() }
    }

    #[repr(u32)]
    #[allow(dead_code)]
    enum ScalarBodyStatus { Done, Unlowered, Subgroup, RayQuery }

    impl ScalarBodyStatus {
        fn result(self) -> Result<(), &'static str> {
            match self {
                Self::Done => Ok(()),
                Self::Unlowered => Err("原生操作尚未降低到CPU执行IR"),
                Self::Subgroup => Err("CPU 后端不能执行 GPU subgroup 协作"),
                Self::RayQuery => Err("CPU 后端不能执行硬件光线查询"),
            }
        }
    }

    #[repr(C)]
    struct NativeOperationRange { start: usize, end: usize, nested: u32 }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct NativeReferenceHost {
        external: unsafe extern "C" fn(Slot, usize, Span, Span),
        defined: unsafe extern "C" fn(Slot, usize, Span),
        print: unsafe extern "C" fn(Slot, usize, Scalar),
        direct_call: unsafe extern "C" fn(Slot, usize),
        indirect_call: unsafe extern "C" fn(Slot),
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct TileBodyHost {
        reads: Span,
        private_slots: Span,
        stack_end: u32,
        observe: unsafe extern "C" fn(Slot, usize, usize, *const ParallelRangePart),
    }

    unsafe extern "C" fn observe_parallel(slot: Slot, start: usize, end: usize, part: *const ParallelRangePart) {
        unsafe { emitter(slot) }.parallel_abi_range(start..end, unsafe { *part });
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct ScalarHost {
        position: unsafe extern "C" fn(Slot) -> usize,
        publish: unsafe extern "C" fn(Slot, *const Inst, NativeOperationRange),
        addresses: IndexedAddressHost,
        reserve: unsafe extern "C" fn(Slot, usize) -> NativeCodeBuffer,
        commit: unsafe extern "C" fn(Slot, usize),
        literals: *mut LiteralUses,
        references: NativeReferenceHost,
        tile: TileBodyHost,
        abi_scalar_offset: u32,
        abi_field_offset: u32,
        textures: Span,
        buffer_count: usize,
    }

    unsafe extern "C" fn reserve_scalar(slot: Slot, count: usize) -> NativeCodeBuffer {
        unsafe { emitter(slot) }.reserve_native_code(count)
    }

    unsafe extern "C" fn commit_scalar(slot: Slot, end: usize) {
        unsafe { emitter(slot).commit_native_code(end) };
    }

    unsafe extern "C" fn publish_external(slot: Slot, offset: usize, library: Span, symbol: Span) {
        let lib = unsafe { library.as_slice::<u8>() };
        let sym = unsafe { symbol.as_slice::<u8>() };
        unsafe { native_code_push_reloc(emitter(slot).native.handle(), offset, 1, 0, lib.as_ptr(), lib.len(), sym.as_ptr(), sym.len()) };
    }

    unsafe extern "C" fn publish_defined(slot: Slot, offset: usize, name: Span) {
        let text = unsafe { name.as_slice::<u8>() };
        unsafe { native_code_push_reloc(emitter(slot).native.handle(), offset, 2, 0, text.as_ptr(), text.len(), std::ptr::null(), 0) };
    }

    unsafe extern "C" fn publish_print(slot: Slot, offset: usize, scalar: Scalar) {
        unsafe { native_code_push_reloc(emitter(slot).native.handle(), offset, 0, scalar as u32, std::ptr::null(), 0, std::ptr::null(), 0) };
    }

    unsafe extern "C" fn publish_direct_call(slot: Slot, offset: usize) {
        unsafe { native_code_push_call(emitter(slot).native.handle(), offset, 1) };
    }

    unsafe extern "C" fn publish_indirect_call(slot: Slot) {
        unsafe { native_code_push_call(emitter(slot).native.handle(), 0, 0) };
    }

    unsafe extern "C" fn scalar_position(slot: Slot) -> usize {
        unsafe { &*slot.cast::<Emitter<'_>>() }.native.summary().bytes.length
    }

    fn publish_operation(slot: Slot, range: NativeOperationRange, origin: OperationOrigin) {
        unsafe { emitter(slot) }.operation_ranges.push(crate::native::OperationRange {
            start: range.start, end: range.end, includes_nested_operations: range.nested != 0, origin,
        });
    }

    unsafe extern "C" fn publish_scalar(slot: Slot, inst: *const Inst, range: NativeOperationRange) {
        publish_operation(slot, range, OperationOrigin::from_instruction(unsafe { &*inst }));
    }

    unsafe extern "C" fn publish_entry(slot: Slot, _: *const Inst, range: NativeOperationRange) {
        publish_operation(slot, range, OperationOrigin::default());
    }

    impl ScalarHost {
        unsafe fn new(slot: Slot) -> Self {
            let emitter = slot.cast::<Emitter<'_>>();
            let e = unsafe { &*emitter };
            Self {
                position: scalar_position,
                publish: publish_scalar,
                addresses: e.frame.result.addresses,
                reserve: reserve_scalar,
                commit: commit_scalar,
                literals: unsafe { std::ptr::addr_of_mut!((*emitter).literals) },
                references: NativeReferenceHost {
                    external: publish_external,
                    defined: publish_defined,
                    print: publish_print,
                    direct_call: publish_direct_call,
                    indirect_call: publish_indirect_call,
                },
                tile: TileBodyHost { reads: e.tile_reads, private_slots: e.frame.result.private_slots,
                    stack_end: e.frame.result.storage.end as u32, observe: observe_parallel },
                abi_scalar_offset: std::mem::offset_of!((Scalar, u32), 0) as u32,
                abi_field_offset: std::mem::offset_of!((Scalar, u32), 1) as u32,
                textures: Span::slice(e.textures),
                buffer_count: e.buffer_count,
            }
        }
    }

    pub(crate) fn emit_application(body: &ValueCode) -> Result<NativeCode, &'static str> {
        emit_value(body, &[], Some(&Ty::scalar(Scalar::U32)), false, None, None)
    }
    pub(crate) fn emit_function(function: &FunctionBody) -> Result<NativeCode, &'static str> {
        emit_value(
            &function.body,
            &function.parameters,
            function.result.as_ref(),
            function.fallible,
            function.source_origin.as_ref(),
            Some(&function.name),
        )
    }

    #[repr(C)]
    struct FunctionHost {
        ir: dataflow::Host,
        parameter: unsafe extern "C" fn(*const c_void, usize) -> Node,
        range: *mut AbiRangeKind,
        parameter_origin: unsafe extern "C" fn(*const c_void, usize, *mut Option<std::sync::Arc<ParameterOrigin>>),
        publish: unsafe extern "C" fn(*mut c_void, usize, usize, *mut AbiRangeKind),
    }

    #[repr(C)]
    struct FunctionCodeInput {
        storage: FrameSaveLayout,
        code: dataflow::Span,
        emitter: *mut c_void,
        result: Node,
        flags: u32,
        parameters: usize,
        inputs: dataflow::Span,
        outputs: dataflow::Span,
    }

    #[repr(C)]
    struct FunctionCode { stack: u64, oversized: u32, status: ScalarBodyStatus }

    unsafe extern "C" {
        #[link_name = "bootstrap.x64_instruction::emit_function_code"]
        fn emit_function_code(
            context: *mut c_void, input: FunctionCodeInput, abi: FunctionHost,
            storage: RangeFrameHost, scalar: ScalarHost,
        ) -> FunctionCode;
    }

    #[derive(Clone, Copy)]
    enum FunctionParameters<'a> {
        Checked(&'a [CallParameter]),
        Task(Node),
    }

    impl FunctionParameters<'_> {
        fn len(&self) -> usize {
            match self { Self::Checked(parameters) => parameters.len(), Self::Task(_) => 3 }
        }
    }

    struct FunctionEmission<'a, 'ir> {
        emitter: *mut Emitter<'ir>,
        parameters: FunctionParameters<'a>,
    }

    unsafe extern "C" fn function_parameter(context: *const c_void, index: usize) -> Node {
        let state = unsafe { &*context.cast::<FunctionEmission<'_, '_>>() };
        match state.parameters {
            FunctionParameters::Checked(parameters) => match &parameters[index].kind {
                CallParameterKind::Value(ty) => Node::ty(ty),
                CallParameterKind::Reference { .. } => Node::EMPTY,
            },
            FunctionParameters::Task(parameter) => parameter,
        }
    }

    unsafe extern "C" fn function_parameter_origin(
        context: *const c_void, index: usize, output: *mut Option<std::sync::Arc<ParameterOrigin>>,
    ) {
        let state = unsafe { &*context.cast::<FunctionEmission<'_, '_>>() };
        let origin = match state.parameters {
            FunctionParameters::Checked(parameters) => parameters[index].origin.clone(),
            FunctionParameters::Task(_) => None,
        };
        unsafe { output.write(origin) };
    }

    unsafe extern "C" fn publish_function(context: *mut c_void, start: usize, end: usize, kind: *mut AbiRangeKind) {
        let state = unsafe { &mut *context.cast::<FunctionEmission<'_, '_>>() };
        unsafe { &mut *state.emitter }.record_abi_range(start..end, unsafe { kind.read() });
    }


    fn emit_value(
        body: &ValueCode,
        parameters: &[CallParameter],
        result: Option<&Ty>,
        fallible: bool,
        definition: Option<&SourceOrigin>,
        instance: Option<&str>,
    ) -> Result<NativeCode, &'static str> {
        let (code, registers) = reads::place(&body.code, &body.registers, &[]);
        let source = ValueSource { code: Span::slice(&code), registers: Span::slice(&registers),
            locals: &body.locals, inputs: Span::slice(&body.inputs), outputs: Span::slice(&body.outputs),
            ir: dataflow::HOST, publish: publish_scalar,
            component_offsets: (std::mem::offset_of!((Scalar, u32), 0) as u32, std::mem::offset_of!((Scalar, u32), 1) as u32) };
        emit_value_source(source, FunctionParameters::Checked(parameters), result, fallible, definition, instance)
    }

    #[repr(C)]
    struct TaskEntryProduct {
        code: Span,
        registers: Span,
        inputs: Span,
        parameter: Node,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.task_lower::view_entry"]
        fn view_task_entry(owner: usize) -> TaskEntryProduct;
        #[link_name = "bootstrap.task_lower::release_entry"]
        fn release_task_entry(owner: usize);
    }

    pub(crate) struct TaskEntry(pub(crate) usize);

    impl TaskEntry {
        pub(crate) fn emit(&self, name: &str) -> Result<NativeCode, &'static str> {
            let product = unsafe { view_task_entry(self.0) };
            unsafe { emit_task_entry(name, product.code, product.registers, product.inputs, product.parameter) }
        }
    }

    impl Drop for TaskEntry {
        fn drop(&mut self) {
            unsafe { release_task_entry(self.0) };
        }
    }

    // These spans borrow the live B entry product until emission returns.
    unsafe fn emit_task_entry(name: &str, code: Span, registers: Span, inputs: Span,
        parameter: Node) -> Result<NativeCode, &'static str> {
        let locals = std::collections::BTreeMap::new();
        let source = ValueSource { code, registers, locals: &locals, inputs, outputs: Span::EMPTY,
            ir: dataflow::ENTRY_HOST, publish: publish_entry, component_offsets: (4, 0) };
        emit_value_source(source, FunctionParameters::Task(parameter), None, true, None, Some(name))
    }

    struct ValueSource<'a> {
        code: Span,
        registers: Span,
        locals: &'a std::collections::BTreeMap<usize, Ty>,
        inputs: Span,
        outputs: Span,
        ir: dataflow::Host,
        publish: unsafe extern "C" fn(Slot, *const Inst, NativeOperationRange),
        component_offsets: (u32, u32),
    }

    fn emit_value_source(
        source: ValueSource<'_>, parameters: FunctionParameters<'_>, result: Option<&Ty>, fallible: bool,
        definition: Option<&SourceOrigin>, instance: Option<&str>,
    ) -> Result<NativeCode, &'static str> {
        let frame = NativeFrame::scalar(source.code, source.registers, source.ir, source.locals,
            PrivateSlots::default(), source.inputs, source.outputs);
        let flags = u32::from(fallible) | (frame.result.uses_r15 << 1);
        let abi = FunctionAbi { definition: definition.cloned(), instance: instance.map(str::to_owned), ranges: Vec::new() };
        let mut e = Emitter::entry(frame, Some(abi), &[], 0);

        let emitter = std::ptr::from_mut(&mut e);
        let input = FunctionCodeInput {
            storage: e.frame.result.storage,
            code: source.code,
            emitter: emitter.cast(),
            result: result.map_or(Node::EMPTY, Node::ty),
            flags,
            parameters: parameters.len(),
            inputs: source.inputs,
            outputs: source.outputs,
        };
        let mut emission = FunctionEmission { emitter, parameters };
        let mut range = std::mem::MaybeUninit::<AbiRangeKind>::uninit();
        let function = FunctionHost {
            ir: source.ir, parameter: function_parameter, range: range.as_mut_ptr(),
            parameter_origin: function_parameter_origin, publish: publish_function,
        };
        let mut scalar = unsafe { ScalarHost::new(emitter.cast()) };
        scalar.publish = source.publish;
        (scalar.abi_scalar_offset, scalar.abi_field_offset) = source.component_offsets;
        let compiled = unsafe {
            emit_function_code(
                std::ptr::from_mut(&mut emission).cast(), input, function, RANGE_FRAME_HOST, scalar,
            )
        };
        if compiled.oversized != 0 {
            return Err("应用栈帧超出x64地址编码");
        }
        compiled.status.result()?;
        Ok(e.finish(compiled.stack as u32))
    }

    #[repr(u32)]
    #[derive(Clone, Copy, PartialEq, Eq)]
    enum Pass {
        Reduce,
        ReduceTail,
        Scan,
        ScanPrefix,
        ScanAdd,
        SegmentReduce,
        SegmentPrefix,
        SegmentFinish,
    }
    pub fn emit_custom_reduce_tail(program: &Program, index: usize) -> Result<NativeCode, &'static str> {
        program::emit_custom_entry(program, index, Pass::ReduceTail, "摘要合并需要自定义归约阶段")
    }
    pub fn emit_custom_scan_prefix(program: &Program, index: usize) -> Result<NativeCode, &'static str> {
        program::emit_custom_entry(program, index, Pass::ScanPrefix, "自定义扫描代码生成需要扫描阶段")
    }
    pub fn emit_custom_scan_add(program: &Program, index: usize) -> Result<NativeCode, &'static str> {
        program::emit_custom_entry(program, index, Pass::ScanAdd, "自定义扫描代码生成需要扫描阶段")
    }
    pub fn emit_custom_segmented_prefix(program: &Program, index: usize) -> Result<NativeCode, &'static str> {
        program::emit_custom_entry(program, index, Pass::SegmentPrefix, "分段摘要与段尾代码需要自定义分段归约阶段")
    }
    pub fn emit_custom_segmented_finish(program: &Program, index: usize) -> Result<NativeCode, &'static str> {
        program::emit_custom_entry(program, index, Pass::SegmentFinish, "分段摘要与段尾代码需要自定义分段归约阶段")
    }
    #[derive(Clone, Copy)]
    #[repr(C)]
    struct RangePlan {
        project: u32,
        identity: u32,
        apply: u32,
        finish: u32,
        packed: u32,
        prefix: u32,
        publish: u32,
        payload_bytes: u32,
        summary_words: usize,
        summary_extra: usize,
        buffer_count: usize,
    }

    #[repr(C)]
    struct RangeBlocks {
        body: *mut Vec<Inst>,
        yes: *mut Vec<Inst>,
        no: *mut Vec<Inst>,
        project: *mut Vec<Inst>,
        combine: *mut Vec<Inst>,
    }

    #[repr(C)]
    struct RangeInput {
        pass: Pass,
        has_head: u32,
        head_word: u32,
        counted: u32,
        source: usize,
        target: usize,
        temporary: usize,
        count_binding: usize,
        count_word: u32,
        source_word: u32,
        target_word: u32,
        local_end: usize,
        values: Span,
        source_values: Span,
        initial: Span,
        left: Span,
        source_registers: Span,
        projected: Span,
        result: Span,
        blocks: RangeBlocks,
    }

    #[repr(C)]
    struct RangeBody {
        ends: [usize; 2],
        carry: usize,
        break_on_head: u32,
    }

    #[allow(dead_code)]
    #[repr(u32)]
    enum RangeType { U32, Bool, Value }

    #[repr(C)]
    struct RangeHost {
        ir: dataflow::Host,
        reg: unsafe extern "C" fn(*mut c_void, RangeType, usize) -> Reg,
        local: unsafe extern "C" fn(*mut c_void, RangeType, usize),
        scratch: *mut InstKind,
        block_bytes: usize,
        emit: unsafe extern "C" fn(*mut Vec<Inst>, *mut InstKind),
        move_block: unsafe extern "C" fn(*mut Vec<Inst>, *mut Vec<Inst>),
        take: unsafe extern "C" fn(*mut c_void, *mut c_void),
        size: unsafe extern "C" fn(*const Vec<Inst>) -> usize,
        keep_slot: unsafe extern "C" fn(*mut c_void, usize, bool),
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.cpu_range::cpu_range_plan"]
        fn cpu_range_plan(pass: Pass, value_bytes: u32, has_head: u32, counted: u32, buffers: usize) -> RangePlan;
        #[link_name = "bootstrap.native_entries::prepare_collective_body"]
        fn prepare_collective_body(input: RangeInput, plan: RangePlan, context: *mut c_void,
            writer: RangeHost, placement: RangePlacement) -> RangeBody;
    }

    #[repr(C)]
    struct RangePlacement {
        live: *mut PrivateSlots,
        place: unsafe extern "C" fn(*mut c_void, *mut RangeBody) -> Span,
    }

    struct RangeWriter<'a> {
        code: *mut Vec<Inst>,
        writes: &'a [usize],
        registers: &'a mut Vec<Scalar>,
        locals: &'a mut std::collections::BTreeMap<usize, Ty>,
        reduction: &'a CustomReduction,
        live: *mut PrivateSlots,
    }

    unsafe extern "C" fn range_reg(context: *mut c_void, ty: RangeType, component: usize) -> Reg {
        let writer = unsafe { &mut *context.cast::<RangeWriter<'_>>() };
        let scalar = match ty {
            RangeType::U32 => Scalar::U32,
            RangeType::Bool => Scalar::Bool,
            RangeType::Value => writer.reduction.ty.components[component].0,
        };
        let reg = writer.registers.len();
        writer.registers.push(scalar);
        reg
    }

    unsafe extern "C" fn range_local(context: *mut c_void, ty: RangeType, end: usize) {
        let writer = unsafe { &mut *context.cast::<RangeWriter<'_>>() };
        let layout = match ty {
            RangeType::U32 => Ty::scalar(Scalar::U32),
            RangeType::Bool => Ty::scalar(Scalar::Bool),
            RangeType::Value => writer.reduction.ty.clone(),
        };
        writer.locals.insert(end, layout);
    }

    unsafe extern "C" fn range_emit(block: *mut Vec<Inst>, instruction: *mut InstKind) {
        unsafe { &mut *block }.push(Inst::new(unsafe { instruction.read() }));
    }

    unsafe extern "C" fn range_size(block: *const Vec<Inst>) -> usize {
        unsafe { &*block }.len()
    }

    unsafe extern "C" fn keep_range_slot(context: *mut c_void, slot: usize, local: bool) {
        let writer = unsafe { &mut *context.cast::<RangeWriter<'_>>() };
        unsafe { &mut *writer.live }.insert(if local { PrivateSlot::Local(slot) } else { PrivateSlot::Register(slot) });
    }

    unsafe extern "C" fn place_collective_reads(context: *mut c_void, phases: *mut RangeBody) -> Span {
        let writer = unsafe { &mut *context.cast::<RangeWriter<'_>>() };
        let code = unsafe { &mut *writer.code };
        reads::place_phases(code, writer.registers, writer.writes, unsafe { &mut (*phases).ends });
        Span::slice(code)
    }

    #[repr(C)]
    struct CustomRangeInput {
        code: Span,
        summary: Span,
        body: RangeBody,
        plan: RangePlan,
        storage: FrameSaveLayout,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.x64_instruction::emit_custom_range"]
        fn emit_custom_range(
            emitter: *mut c_void, input: CustomRangeInput, scalar: ScalarHost, frame: RangeFrameHost,
        ) -> RangeBodyProduct;
    }

    fn emit_custom(
        program: &Program,
        index: usize,
        r: &CustomReduction,
        pass: Pass,
        head_word: Option<u32>,
        count: Option<PrefixCount>,
    ) -> Result<NativeCode, &'static str> {
        let private = program.buffers.len();
        let counted = count.is_some();
        let has_head = u32::from(head_word.is_some());
        let plan = unsafe { cpu_range_plan(pass, r.ty.size, has_head, u32::from(counted), private) };
        let stage = &program.stages[index];
        let kernel = crate::optimize::prepare_cpu_reduction(r, plan.project, plan.identity);
        let mut lowered = kernel.stage;
        let [_, mut project, mut combine] = kernel.parts;

        let mut yes = Vec::new();
        let mut no = Vec::new();
        let mut live = PrivateSlots::default();
        let code = &raw mut lowered.code;
        let input = RangeInput {
            pass, has_head, head_word: head_word.unwrap_or_default(), counted: u32::from(counted),
            source: r.fields.source, target: r.fields.target, temporary: private,
            count_binding: count.as_ref().map_or(0, |count| count.binding),
            count_word: count.as_ref().map_or(0, |count| count.word),
            source_word: r.fields.source_word, target_word: r.fields.target_word,
            local_end: lowered.locals.last_key_value().map_or(0, |(&end, _)| end),
            values: Span::slice(&r.ty.components), source_values: Span::slice(&r.source_ty.components),
            initial: Span::slice(&kernel.initial), left: Span::slice(&kernel.left),
            source_registers: Span::slice(&kernel.source), projected: Span::slice(&kernel.projected),
            result: Span::slice(&kernel.result),
            blocks: RangeBlocks {
                body: code, yes: &mut yes, no: &mut no,
                project: &mut project, combine: &mut combine,
            },
        };
        let placement = RangePlacement { live: &mut live, place: place_collective_reads };
        let mut writer = RangeWriter {
            code, writes: &stage.writes, registers: &mut lowered.registers,
            locals: &mut lowered.locals, reduction: r, live: placement.live,
        };
        let mut instruction = std::mem::MaybeUninit::<InstKind>::uninit();
        let host = RangeHost {
            ir: dataflow::HOST, reg: range_reg, local: range_local,
            scratch: instruction.as_mut_ptr(), block_bytes: std::mem::size_of::<Vec<Inst>>(),
            emit: range_emit, move_block: crate::optimize::move_code, take: dataflow::take_block,
            size: range_size, keep_slot: keep_range_slot,
        };
        let body = unsafe {
            prepare_collective_body(input, plan, std::ptr::from_mut(&mut writer).cast(), host, placement)
        };
        let frame = NativeFrame::scalar(Span::slice(&lowered.code), Span::slice(&lowered.registers), dataflow::HOST, &lowered.locals, live, Span::EMPTY, Span::EMPTY);
        let mut e = Emitter::entry(frame, None, &program.textures, plan.buffer_count);
        let emitter = std::ptr::from_mut(&mut e);
        let input = CustomRangeInput {
            code: Span::slice(&lowered.code), summary: Span::slice(&r.ty.components),
            body, plan, storage: e.frame.result.storage,
        };
        let emitted = unsafe {
            emit_custom_range(emitter.cast(), input, ScalarHost::new(emitter.cast()), RANGE_FRAME_HOST)
        };
        emitted.finish(e, "原生集合栈帧超过 x64 范围函数 ABI")
    }
}
