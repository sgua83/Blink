//! 完整程序的机器码编译由编译器拥有；执行器只装载已生成的范围与集合入口。
use super::*;
use crate::names::ModuleName;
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
    let plan = ExecutionPlan::from_program(program, layout, program.requirements(), program.execution_buffers());
    Ok(unsafe { ProgramImage::from_compiler_output(plan, stages, functions, None) })
}

pub(crate) fn compile_in<P: Deref<Target = Program>>(
    worker: &crate::compiler::Worker, program: P,
) -> Result<ProgramImage<P>, String> {
    let (layout, stages) = compile_stages(worker, &program)?.into_iter().unzip();
    let functions = compile_functions(worker, &program)?;
    let resources=program.resources.as_ref().map(|resources|
        crate::resource::compile_image(resources,worker).map_err(|error|error.to_string())).transpose()?;
    Ok(unsafe { ProgramImage::from_compiler_output(ExecutionPlan::from_program(&program, layout, program.requirements(), program.execution_buffers()), stages, functions,resources) })
}
impl crate::Compiler {
    pub fn native<P: Deref<Target = Program>>(&self, program: P) -> Result<ProgramImage<P>, String> {
        self.native_with_inputs(program, Vec::new())
    }
    /// 根代码生成后，由原链接器消费实际对象／静态库；提供者源实现不参与本阶段。
    pub fn native_with_inputs<P: Deref<Target = Program>>(
        &self, program: P, inputs: Vec<crate::object::Input>,
    ) -> Result<ProgramImage<P>, String> {
        let source = &*program;
        self.execute(|worker| {
            let mut image = compile_in(worker, source)?;
            let link = image.module_link();
            link_inputs(link, inputs, std::iter::empty(), |names| {
                crate::linker::bind_root_contracts(names, |name| {
                    source.imports.get(name).map(Vec::as_slice)
                })
            })?;
            Ok::<_, String>(image)
        }).map_err(|error| error.to_string()).map(|image| {
            // The worker compiled the original program borrowed from P.
            unsafe { image.with_entry_type() }
        })
    }
}

/// Names borrow the original root code. Only the linked output can change.
pub(crate) struct ModuleLink<'a> {
    pub(crate) local: Vec<ModuleName<'a>>,
    pub(crate) external: Vec<ModuleName<'a>>,
    pub(crate) types: usize,
    pub(crate) programs: usize,
    pub(crate) output: &'a mut Option<crate::native::ModuleCode>,
}

pub(crate) fn link_inputs<'a, 'object>(
    image: ModuleLink<'a>, inputs: Vec<crate::object::Input>,
    borrowed: impl IntoIterator<Item = &'object crate::object::Object>,
    bind_roots: impl FnOnce(&[ModuleName<'a>]) -> Result<crate::linker::RootBindings<'a>, String>,
) -> Result<bool, String> {
    let linked = if image.external.is_empty() {
        None
    } else {
        let roots = bind_roots(&image.external)?;
        let types = u32::try_from(image.types).map_err(|error| error.to_string())?;
        let programs = u32::try_from(image.programs).map_err(|error| error.to_string())?;
        crate::linker::native::modules(inputs, borrowed, &roots, &image.local, types, programs)
            .map_err(|error| error.to_string())?
    };
    if *image.output == linked {
        return Ok(false);
    }
    *image.output = linked;
    Ok(true)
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
struct RangeSlots {
    first: *mut Option<NativeCode>,
    second: *mut Option<NativeCode>,
    third: *mut Option<NativeCode>,
}

#[allow(dead_code)]
#[repr(u32)]
enum RangeShape { Element, ReduceTail, CustomScan, SegmentedFinish, ScanAdd, CompactScatter, Sort }

#[repr(C)]
struct RangeProduct {
    shape: RangeShape,
    has_values: u32,
    words: usize,
    source: usize,
    target: usize,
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
    slots: RangeSlots,
    publish: unsafe extern "C" fn(*mut c_void, *mut Option<NativeCode>, CollectiveLeaf),
    initialize: unsafe extern "C" fn(*mut c_void, CollectiveLeaf),
    map: unsafe extern "C" fn(*mut c_void, *mut Option<NativeCode>) -> u32,
    custom: unsafe extern "C" fn(*mut c_void, CustomSource, custom_reduce::Pass, *mut Option<NativeCode>) -> u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.x64_instruction::emit_ranges"]
    fn emit_ranges(source: RangeSource, complete: u32, sink: RangeSink) -> RangeProduct;
    #[link_name = "bootstrap.x64_instruction::resolve_custom_range"]
    fn resolve_custom_range(source: RangeSource, pass: custom_reduce::Pass) -> CustomSource;
    #[link_name = "bootstrap.x64_instruction::emit_builtin_range"]
    fn emit_builtin_range(source: RangeSource, entry: LeafEntry, key: usize, storage: LeafStorage) -> CollectiveLeaf;
}

struct RangeEmission<'a> {
    program: &'a Program,
    index: usize,
    inputs: crate::ir::dataflow::InputFragments,
    reads: Vec<crate::ir::dataflow::TileUse>,
    tile_layout: crate::ir::dataflow::TileLayout,
    leaf: NativeLeaf,
    initializers: Vec<NativeCode>,
    error: Option<&'static str>,
}

impl<'a> RangeEmission<'a> {
    fn new(program: &'a Program, index: usize) -> Self {
        let (layout, inputs, reads) = program.stages()[index].tile_layout(false);
        Self {
            program, index, inputs, reads, tile_layout: layout.words, leaf: NativeLeaf::new(),
            initializers: Vec::new(), error: None,
        }
    }

    fn generated(&mut self, destination: &mut Option<NativeCode>, result: Result<NativeCode, &'static str>) -> u32 {
        match result {
            Ok(code) => { *destination = Some(code); 1 }
            Err(error) => { self.error = Some(error); 0 }
        }
    }

    fn generate(&mut self, complete: u32, code: &mut [Option<NativeCode>; 3]) -> Result<RangeProduct, &'static str> {
        let source = RangeSource::new(self.program, Node::operation(&self.program.stages()[self.index].operation));
        let [first, second, third] = code;
        let context = std::ptr::from_mut(self);
        // Code slots stay outside the mutable host context for the whole synchronous B call.
        let sink = RangeSink {
            context: context.cast(),
            leaf: LeafStorage { context: unsafe { &raw mut (*context).leaf }, reserve: reserve_leaf },
            slots: RangeSlots { first, second, third },
            publish: publish_range_leaf,
            initialize: initialize_range_leaf,
            map: emit_range_map,
            custom: emit_range_custom,
        };
        let product = unsafe { emit_ranges(source, complete, sink) };
        self.error.map_or(Ok(product), Err)
    }

    fn finish(self, product: RangeProduct, [first, second, third]: [Option<NativeCode>; 3]) -> (ExecutionStage, StageCode) {
        let stage = &self.program.stages()[self.index];
        let layout = ExecutionStage::from_stage(stage, dataflow::input_snapshot_words(&self.inputs));
        let continuation = match product.shape {
            RangeShape::Element => None,
            RangeShape::ReduceTail => Some(ContinuationCode::ReductionTail(second.unwrap())),
            RangeShape::CustomScan => Some(ContinuationCode::Scan {
                prefix: second.unwrap(), apply: third.unwrap(),
                source: product.source, target: product.target,
            }),
            RangeShape::SegmentedFinish => Some(ContinuationCode::SegmentedFinish(second.unwrap())),
            RangeShape::ScanAdd => Some(ContinuationCode::ScanAdd(second.unwrap())),
            RangeShape::CompactScatter => Some(ContinuationCode::CompactScatter(second.unwrap())),
            RangeShape::Sort => {
                return (layout, StageCode::Sort(SortCode {
                    source: product.source, target: product.target, initialize: self.initializers,
                    histogram: first.unwrap(), scatter: second.unwrap(), gather: third.unwrap(),
                }));
            }
        };
        let result = if product.has_values == 0 { RangeResult::None } else { RangeResult::Values(product.words) };
        (layout, StageCode::Element { main: first.unwrap(), continuation, result })
    }
}

unsafe extern "C" fn publish_range_leaf(context: *mut c_void, destination: *mut Option<NativeCode>, facts: CollectiveLeaf) {
    let emission = unsafe { &mut *context.cast::<RangeEmission<'_>>() };
    let code = unsafe { emission.leaf.finish(facts) };
    unsafe { *destination = Some(code) };
}

unsafe extern "C" fn initialize_range_leaf(context: *mut c_void, facts: CollectiveLeaf) {
    let emission = unsafe { &mut *context.cast::<RangeEmission<'_>>() };
    let code = unsafe { emission.leaf.finish(facts) };
    emission.initializers.push(code);
}

unsafe extern "C" fn emit_range_map(context: *mut c_void, destination: *mut Option<NativeCode>) -> u32 {
    let emission = unsafe { &mut *context.cast::<RangeEmission<'_>>() };
    let code = emit_map(emission.program, emission.index, &emission.inputs, &emission.reads,
        std::mem::take(&mut emission.tile_layout));
    emission.generated(unsafe { &mut *destination }, code)
}

impl CustomSource {
    // B selects the actual stage-owned values and optional head field for this synchronous emission.
    unsafe fn emit(self, program: &Program, index: usize, pass: custom_reduce::Pass) -> Result<NativeCode, &'static str> {
        let values = unsafe { &*self.values };
        let head = unsafe { self.head.as_ref().copied() };
        let count = (self.counted != 0).then_some(PrefixCount { binding: self.count_binding, word: self.count_word });
        custom_reduce::emit(program, index, values, pass, head, count)
    }
}

unsafe extern "C" fn emit_range_custom(
    context: *mut c_void, source: CustomSource, pass: custom_reduce::Pass, destination: *mut Option<NativeCode>,
) -> u32 {
    let emission = unsafe { &mut *context.cast::<RangeEmission<'_>>() };
    let code = unsafe { source.emit(emission.program, emission.index, pass) };
    emission.generated(unsafe { &mut *destination }, code)
}

pub(super) fn emit_custom_entry(
    program: &Program, index: usize, pass: custom_reduce::Pass, wrong_operation: &'static str,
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
    let mut leaf = NativeLeaf::new();
    let facts = unsafe { emit_builtin_range(RangeSource::new(program, operation), entry, key, leaf.storage()) };
    unsafe { leaf.finish(facts) }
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
    emission.generate(0, &mut code)?;
    let [main, _, _] = code;
    Ok(main.unwrap())
}

pub(crate) fn compile_stage(program: &Program, index: usize) -> Result<(ExecutionStage, StageCode), &'static str> {
    let mut emission = RangeEmission::new(program, index);
    let mut code = Default::default();
    let product = emission.generate(1, &mut code)?;
    Ok(emission.finish(product, code))
}
