//! 原生执行只消费接口、访问依赖和调度布局；值函数与指令属于编译阶段。
use super::*;
use super::dataflow::{Host, Node, Span, HOST};
use crate::resource::Value;
use std::{ffi::c_void, ptr};
use std::{collections::{BTreeMap, BTreeSet}, ops::Deref};

/// A common field value in the original Scalar's ordered numeric encoding.
/// Binding and byte offset name the actual logical input, never an SSA value.
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub struct ElementRange {
    pub binding: usize,
    pub offset: u32,
    pub scalar: Scalar,
    pub intervals: Vec<(Bits, Bits)>,
    /// Fixed raw bits (mask, value), intersected with these ordered intervals.
    pub known_bits: (Bits, Bits),
}
impl ElementRange {
    pub fn within(&self, required: &Self) -> bool {
        within(self.scalar, &self.intervals, &required.intervals, self.known_bits, required.known_bits)
    }

    /// Intersect the two interval unions and fixed bits, keeping ordered, disjoint intervals.
    pub fn intersect(&mut self, other: &Self) {
        let (intervals, known_bits) = intersect(
            &self.intervals, &other.intervals, self.known_bits, other.known_bits,
        );
        self.known_bits = known_bits;
        if intervals.is_empty() {
            self.intervals.clear();
        } else {
            self.intervals = intervals;
        }
    }
}
pub(crate) type Pair = (Bits, Bits);
type Read = unsafe extern "C" fn(*const c_void, usize) -> BitRange;
type Push = unsafe extern "C" fn(*mut c_void, BitRange);

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
#[repr(C)]
pub(crate) struct BitRange {
    pub(crate) lower: Bits,
    pub(crate) upper: Bits,
}

impl From<Pair> for BitRange {
    fn from((lower, upper): Pair) -> Self {
        Self { lower, upper }
    }
}

impl From<BitRange> for Pair {
    fn from(range: BitRange) -> Self {
        (range.lower, range.upper)
    }
}

#[repr(C)]
pub(crate) struct BitPattern {
    mask: Bits,
    value: Bits,
}

impl From<Pair> for BitPattern {
    fn from((mask, value): Pair) -> Self {
        Self { mask, value }
    }
}

#[repr(C)]
struct RangeQuery {
    order_bias: Bits,
    range: BitRange,
    known: BitPattern,
    required: BitPattern,
}

#[repr(C)]
pub(crate) struct RangeInput {
    values: *const c_void,
    count: usize,
    get: Read,
}

impl RangeInput {
    pub(crate) fn borrowed(values: &&[Pair]) -> Self {
        Self { values: ptr::from_ref(values).cast(), count: values.len(), get: interval }
    }

    #[cfg(feature = "compiler")]
    pub(crate) fn records(values: &[BitRange], get: Read) -> Self {
        Self { values: values.as_ptr().cast(), count: values.len(), get }
    }
}

unsafe extern "C" {
    #[link_name = "codec.scalar_ranges::covers_range"]
    fn covers_range(query: &RangeQuery, intervals: *const c_void, count: usize, get: Read) -> u32;
    #[link_name = "codec.scalar_ranges::element_ranges_within"]
    fn element_ranges_within(actual: RangeInput, allowed: RangeInput, order_bias: Bits,
        known: BitPattern, required: BitPattern) -> u32;
    #[link_name = "codec.scalar_ranges::intersect_element_ranges"]
    fn intersect_element_ranges(left: RangeInput, right: RangeInput, left_bits: BitPattern, right_bits: BitPattern, output: *mut c_void,
        push: Push) -> BitPattern;
}

pub(crate) unsafe extern "C" fn interval(source: *const c_void, index: usize) -> BitRange {
    let ranges = unsafe { &*source.cast::<&[Pair]>() };
    ranges[index].into()
}

pub(crate) unsafe extern "C" fn push(source: *mut c_void, value: BitRange) {
    unsafe { &mut *source.cast::<Vec<Pair>>() }.push(value.into());
}

pub(super) fn covers(scalar: Scalar, range: Pair, known: Pair, intervals: &[Pair], required: Pair) -> bool {
    let query = RangeQuery { order_bias: scalar.order_bias(), range: range.into(),
        known: known.into(), required: required.into() };
    let input = RangeInput::borrowed(&intervals);
    unsafe { covers_range(&query, input.values, input.count, input.get) != 0 }
}

pub(super) fn within(scalar: Scalar, actual: &[Pair], allowed: &[Pair], known: Pair, required: Pair) -> bool {
    unsafe {
        element_ranges_within(RangeInput::borrowed(&actual), RangeInput::borrowed(&allowed),
            scalar.order_bias(), known.into(), required.into()) != 0
    }
}

fn intersect(left: &[Pair], right: &[Pair], left_bits: Pair, right_bits: Pair) -> (Vec<Pair>, Pair) {
    let mut output = Vec::new();
    let bits = unsafe {
        intersect_element_ranges(RangeInput::borrowed(&left), RangeInput::borrowed(&right),
            left_bits.into(), right_bits.into(), ptr::from_mut(&mut output).cast(), push)
    };
    (output, (bits.mask, bits.value))
}

#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum ElementFact {
    Range(ElementRange),
    Index { binding: usize, offset: u32, target: usize },
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct DeviceRequirements {
    pub ray_query: bool,
    pub float64: bool,
    pub integer8: bool,
    pub integer16: bool,
    pub atomic64: bool,
    pub shared_atomic64: bool,
    pub float32_preserve: bool,
    pub float64_preserve: bool,
    pub sorting: bool,
    pub maximal_reconvergence: bool,
    pub texture_indexing: bool,
    pub position_fetch: bool,
    pub subgroup: SubgroupCapabilities,
}

impl DeviceRequirements {
    /// Include the features required by another program on the same logical device.
    pub fn include(&mut self, required: Self) {
        unsafe extern "C" {
            #[link_name = "codec.value_wire::union_device_requirements"]
            fn include(existing: &mut DeviceRequirements, required: &DeviceRequirements);
        }
        unsafe { include(self, &required) };
    }
}

const _: () = {
    use crate::codec::{ReadStatus, contracts::{self, Native, Slot}};

    unsafe extern "C" {
        #[link_name = "codec.value_wire::contract_write_device_requirements"]
        fn write(value: &DeviceRequirements, output: Slot, append: unsafe extern "C" fn(Slot, *const u8, usize));
        #[link_name = "codec.value_wire::contract_read_device_requirements"]
        fn read(input: contracts::Bytes, position: *mut usize, output: &mut DeviceRequirements) -> ReadStatus;
    }

    impl Native for DeviceRequirements {
        fn empty() -> Self { Self::default() }
        unsafe fn write(&self, output: Slot) {
            unsafe { write(self, output, contracts::append) }
        }
        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            let (bytes, position) = unsafe { contracts::input(context) };
            unsafe { read(bytes, position, output) }
        }
    }
    contracts::codec!(DeviceRequirements);
};

pub trait ProgramInterface {
    fn name(&self) -> &str;
    fn target(&self) -> crate::ast::Target;
    fn buffers(&self) -> &[Buffer];
    fn accelerations(&self) -> &[String];
    fn textures(&self) -> &[TextureBinding];
    fn uniforms(&self) -> &[Uniform];
    fn uniform_bytes(&self) -> u32;
    fn writable_texture_count(&self) -> u32 {
        self.textures().iter().filter(|texture| texture.writable()).count() as u32
    }
    fn texture_row_width_start(&self) -> u32 {
        self.uniform_bytes() - 4 * self.writable_texture_count()
    }
    fn prefix_requirements(&self) -> &[PrefixRelation];
    fn prefix_guarantees(&self) -> &[PrefixRelation];
    fn element_requirements(&self) -> &[ElementFact];
    fn element_guarantees(&self) -> &[ElementFact];
    fn requires_bindings(&self) -> bool {
        !self.prefix_requirements().is_empty() || !self.element_requirements().is_empty()
    }
    fn length_requirements(&self) -> &[(usize, usize)];
    fn same_length(&self, a: usize, b: usize) -> bool {
        let relations = self.length_requirements();
        dataflow::same_length(self.buffers(), relations, a, b)
    }
    fn requirements(&self) -> DeviceRequirements;
}
macro_rules! interface_fields {
    ($vis:vis,) => {
        $vis fn name(&self) -> &str { &self.name }
        $vis fn target(&self) -> crate::ast::Target { self.target }
        $vis fn buffers(&self) -> &[Buffer] { &self.buffers }
        $vis fn accelerations(&self) -> &[String] { &self.accelerations }
        $vis fn textures(&self) -> &[TextureBinding] { &self.textures }
        $vis fn uniforms(&self) -> &[Uniform] { &self.uniforms }
        $vis fn uniform_bytes(&self) -> u32 { self.uniform_bytes }
        $vis fn prefix_requirements(&self) -> &[PrefixRelation] { &self.prefix_requirements }
        $vis fn prefix_guarantees(&self) -> &[PrefixRelation] { &self.prefix_guarantees }
        $vis fn element_requirements(&self) -> &[ElementFact] { &self.element_requirements }
        $vis fn element_guarantees(&self) -> &[ElementFact] { &self.element_guarantees }
        $vis fn length_requirements(&self) -> &[(usize, usize)] { &self.length_requirements }
    };
}
#[cfg(feature = "compiler")]
impl ProgramInterface for Program {
    interface_fields!(,);
    fn requirements(&self) -> DeviceRequirements {
        dataflow::program_requirements(self)
    }
}
impl<T: Deref> ProgramInterface for T
where
    T::Target: ProgramInterface,
{
    fn name(&self) -> &str {
        self.deref().name()
    }
    fn target(&self) -> crate::ast::Target {
        self.deref().target()
    }
    fn buffers(&self) -> &[Buffer] {
        self.deref().buffers()
    }
    fn accelerations(&self) -> &[String] {
        self.deref().accelerations()
    }
    fn textures(&self) -> &[TextureBinding] {
        self.deref().textures()
    }
    fn uniforms(&self) -> &[Uniform] {
        self.deref().uniforms()
    }
    fn uniform_bytes(&self) -> u32 {
        self.deref().uniform_bytes()
    }
    fn prefix_requirements(&self) -> &[PrefixRelation] {
        self.deref().prefix_requirements()
    }
    fn prefix_guarantees(&self) -> &[PrefixRelation] {
        self.deref().prefix_guarantees()
    }
    fn element_requirements(&self) -> &[ElementFact] {
        self.deref().element_requirements()
    }
    fn element_guarantees(&self) -> &[ElementFact] {
        self.deref().element_guarantees()
    }
    fn length_requirements(&self) -> &[(usize, usize)] {
        self.deref().length_requirements()
    }
    fn requirements(&self) -> DeviceRequirements {
        self.deref().requirements()
    }
}
#[derive(Clone, Debug)]
pub struct ProgramLayout {
    pub write_regions: BTreeMap<usize, BTreeSet<(u32, u32)>>,
    pub name: String,
    pub target: crate::ast::Target,
    pub buffers: Vec<Buffer>,
    pub accelerations: Vec<String>,
    pub textures: Vec<TextureBinding>,
    pub uniforms: Vec<Uniform>,
    pub uniform_bytes: u32,
    pub prefix_requirements: Vec<PrefixRelation>,
    pub prefix_guarantees: Vec<PrefixRelation>,
    pub element_requirements: Vec<ElementFact>,
    pub element_guarantees: Vec<ElementFact>,
    pub length_requirements: Vec<(usize, usize)>,
    pub requirements: DeviceRequirements,
}
crate::codec::contracts::projected_record!(ProgramLayout,
    "codec.resource_plan::resource_write_program_layout", "codec.resource_plan::resource_read_program_layout", {
        write_regions: BTreeMap<usize, BTreeSet<(u32, u32)>>,
        name: String,
        target: crate::ast::Target,
        buffers: Vec<Buffer>,
        accelerations: Vec<String>,
        textures: Vec<TextureBinding>,
        uniforms: Vec<Uniform>,
        uniform_bytes: u32,
        prefix_requirements: Vec<PrefixRelation>,
        prefix_guarantees: Vec<PrefixRelation>,
        element_requirements: Vec<ElementFact>,
        element_guarantees: Vec<ElementFact>,
        length_requirements: Vec<(usize, usize)>,
        requirements: DeviceRequirements,
    });

impl ProgramInterface for ProgramLayout {
    interface_fields!(,);
    fn requirements(&self) -> DeviceRequirements {
        self.requirements
    }
}
impl ProgramLayout {
    interface_fields!(pub,);
    pub fn requirements(&self) -> DeviceRequirements {
        self.requirements
    }
    pub fn has_writable_textures(&self) -> bool {
        self.writable_texture_count() != 0
    }
    pub fn texture_count(&self) -> usize {
        dataflow::texture_slots(&self.textures)
    }
    pub fn texture_offset(&self, binding: usize) -> usize {
        dataflow::texture_slots(&self.textures[..binding])
    }
}
#[derive(Clone, Debug)]
pub struct ReductionLayout {
    pub fields: Reduction,
    pub ty: Ty,
}
impl custom_reduce::ReductionShape for ReductionLayout {
    fn value_type(&self) -> &Ty {
        &self.ty
    }
    fn fields(&self) -> &Reduction {
        &self.fields
    }
}
#[cfg(feature = "compiler")]
impl From<&CustomReduction> for ReductionLayout {
    fn from(value: &CustomReduction) -> Self {
        Self {
            fields: value.fields.clone(),
            ty: value.ty.clone(),
        }
    }
}
#[derive(Clone, Debug)]
pub struct ExecutionStage {
    pub domain: usize,
    pub prefix: Option<PrefixCount>,
    pub selection: Option<Selection>,
    pub operation: Operation<ReductionLayout>,
    pub reads: Vec<usize>,
    pub writes: Vec<usize>,
    pub write_regions: BTreeMap<usize, BTreeSet<(u32, u32)>>,
    pub prefix_guarantees: Vec<PrefixRelation>,
    pub element_guarantees: Vec<ElementFact>,
    pub inputs: BTreeSet<(usize, u32)>,
    pub tile_scope: bool,
    pub width: u32,
    /// 该阶段实际着色器使用的展平纹理绑定位置。
    pub texture_slots: Vec<usize>,
    /// GPU各入口静态Workgroup声明总字节的峰值，由发射者交出；CPU映像不分配Workgroup。
    pub shared_bytes: u64,
}
impl ExecutionStage {
    #[cfg(feature = "compiler")]
    pub(crate) fn from_stage(stage: &Stage, inputs: BTreeSet<(usize, u32)>) -> Self {
        let operation = match &stage.operation {
            Operation::Map => Operation::Map,
            Operation::Reduce(r) => Operation::Reduce(r.clone()),
            Operation::CustomReduce(r) => Operation::CustomReduce(r.into()),
            Operation::CustomScan(r) => Operation::CustomScan(CustomScan {
                values: (&r.values).into(),
                head_word: r.head_word,
            }),
            Operation::CustomSegmentedReduce(r) => {
                Operation::CustomSegmentedReduce(CustomSegmentedReduction {
                    values: (&r.values).into(),
                    head_word: r.head_word,
                    count: r.count,
                })
            }
            Operation::SegmentedReduce(r) => Operation::SegmentedReduce(r.clone()),
            Operation::ScanExclusive(r) => Operation::ScanExclusive(r.clone()),
            Operation::Compact(c) => Operation::Compact(c.clone()),
            Operation::StableSort(s) => Operation::StableSort(s.clone()),
        };
        let tile_width = stage.tile_workgroup_width();
        Self {
            domain: stage.domain,
            prefix: stage.prefix,
            selection: stage.selection,
            operation,
            reads: stage.reads.clone(),
            writes: stage.writes.clone(),
            write_regions: stage.write_regions.clone(),
            prefix_guarantees: stage.prefix_guarantees.clone(),
            element_guarantees: stage.element_guarantees.clone(),
            inputs,
            tile_scope: tile_width.is_some(),
            width: tile_width.unwrap_or(Stage::DEFAULT_WORKGROUP_WIDTH),
            shared_bytes: 0,
            texture_slots: Vec::new(),
        }
    }

    pub fn has_tile_scope(&self) -> bool {
        self.tile_scope
    }
    pub fn workgroup_width(&self) -> u32 {
        self.width
    }
    pub fn shared_bytes(&self) -> u64 {
        self.shared_bytes
    }
    /// 借用本计划持有的实际输入字；集合不复制，寿命归原执行计划。
    pub fn input_words(&self) -> &BTreeSet<(usize, u32)> {
        &self.inputs
    }
}
#[derive(Clone, Debug)]
pub struct ExecutionPlan {
    pub interface: ProgramLayout,
    pub stages: Vec<ExecutionStage>,
    pub indirect_buffer: usize,
    pub auxiliary_buffers: usize,
    pub(crate) native_frame: Option<u32>,
}
impl Deref for ExecutionPlan {
    type Target = ProgramLayout;
    fn deref(&self) -> &Self::Target {
        &self.interface
    }
}
impl ExecutionPlan {
    /// 本次CPU范围私有Frame在原参数块中的真实字节位置；不属于用户uniform。
    pub fn native_frame(&self) -> Option<u32> { self.native_frame }
    pub fn stages(&self) -> &[ExecutionStage] {
        &self.stages
    }
    pub fn indirect_buffer(&self) -> usize {
        self.indirect_buffer
    }
    pub fn selection_buffer(&self) -> usize {
        self.indirect_buffer + 1
    }
    pub fn scan_source_buffer(&self) -> usize {
        self.selection_buffer() + 1
    }
    pub fn auxiliary_buffers(&self) -> usize {
        self.auxiliary_buffers
    }
    pub fn requires_sort(&self) -> bool {
        self.requirements().sorting
    }
    pub fn requires_ray_position_fetch(&self) -> bool {
        self.requirements().position_fetch
    }
    pub fn requires_maximal_reconvergence(&self) -> bool {
        self.requirements().maximal_reconvergence
    }
    pub fn requires_texture_indexing(&self) -> bool {
        self.requirements().texture_indexing
    }
    pub fn subgroup_capabilities(&self) -> SubgroupCapabilities {
        self.requirements().subgroup
    }
    #[cfg(feature = "compiler")]
    pub(crate) fn from_program(
        program: &Program, stages: Vec<ExecutionStage>, requirements: DeviceRequirements,
        buffers: ExecutionBuffers,
    ) -> Self {
        Self {
            interface: ProgramLayout {
                write_regions: program.write_regions(),
                name: program.name.clone(),
                target: program.target,
                buffers: program.buffers.clone(),
                accelerations: program.accelerations.clone(),
                textures: program.textures.clone(),
                uniforms: program.uniforms.clone(),
                uniform_bytes: program.uniform_bytes,
                prefix_requirements: program.prefix_requirements.clone(),
                prefix_guarantees: program.prefix_guarantees.clone(),
                element_requirements: program.element_requirements.clone(),
                element_guarantees: program.element_guarantees.clone(),
                length_requirements: program.length_requirements.clone(),
                requirements,
            },
            stages,
            indirect_buffer: buffers.indirect,
            auxiliary_buffers: buffers.auxiliary,
            native_frame: program.native_frame,
        }
    }
}

#[repr(C)]
struct ArgumentLayout {
    buffers: Span,
    relations: Span,
    uniforms: Span,
    stages: usize,
    bytes: u32,
}

#[repr(C)]
struct ArgumentShape {
    ty: *const c_void,
    count: u32,
    byte_offset: u32,
    projected: u32,
}

#[repr(C)]
struct ArgumentStage {
    domain: usize,
    selection: usize,
    has_selection: u32,
    has_prefix: u32,
    operation: Node,
}

#[repr(C)]
struct ArgumentInput { binding: usize, present: u32 }

#[repr(C)]
struct ArgumentRange { component: usize, intervals: Span }

#[repr(C)]
struct ArgumentInterval { lower: Bits, upper: Bits }

#[repr(C)]
struct ArgumentHost {
    inspect: Host,
    fields: properties::PathHost,
    equal: unsafe extern "C" fn(*const c_void, *const c_void) -> u32,
    allocate: unsafe extern "C" fn(*mut c_void, usize) -> *mut u32,
    shape: unsafe extern "C" fn(*mut c_void) -> ArgumentShape,
    stage: unsafe extern "C" fn(*mut c_void, usize) -> ArgumentStage,
    input: unsafe extern "C" fn(*mut c_void) -> ArgumentInput,
    range: unsafe extern "C" fn(*const c_void) -> ArgumentRange,
    interval: unsafe extern "C" fn(*const c_void) -> ArgumentInterval,
}

#[allow(dead_code)]
#[repr(u32)]
enum ExecutionArgumentStatus {
    Valid, DatasetCount, Layout, FixedCount, SameLength, Selection, Tile, Compact, Sort, Scan,
    CustomScan, CustomSegmentedReduce, SegmentedReduce, UniformCount, UniformType, UniformRange,
}

#[repr(C)]
struct ExecutionArgumentResult { status: ExecutionArgumentStatus, index: usize }

unsafe extern "C" {
    #[link_name = "codec.type_layout::prepare_execution_arguments"]
    fn b_prepare_arguments(layout: ArgumentLayout, shapes: usize, values: Span,
        context: *mut c_void, host: ArgumentHost) -> ExecutionArgumentResult;
}

struct ExecutionArguments<'p, I> {
    program: &'p ExecutionPlan,
    shapes: I,
    words: Vec<u32>,
    inputs: Option<std::collections::btree_set::Iter<'p, (usize, u32)>>,
}

impl<'a, I: ExactSizeIterator<Item = (&'a Ty, u32, Option<u32>)>> ExecutionArguments<'_, I> {
    fn host() -> ArgumentHost {
        ArgumentHost {
            inspect: HOST, fields: properties::path_host(), equal: properties::layout_equal,
            allocate: Self::allocate, shape: Self::shape, stage: Self::stage, input: Self::input,
            range: Self::range, interval: Self::interval,
        }
    }

    unsafe extern "C" fn allocate(context: *mut c_void, count: usize) -> *mut u32 {
        let state = unsafe { &mut *context.cast::<Self>() };
        state.words.resize(count, 0);
        state.words.as_mut_ptr()
    }

    unsafe extern "C" fn shape(context: *mut c_void) -> ArgumentShape {
        let state = unsafe { &mut *context.cast::<Self>() };
        let (ty, count, offset) = state.shapes.next().unwrap();
        ArgumentShape { ty: ptr::from_ref(ty).cast(), count, byte_offset: offset.unwrap_or(0), projected: u32::from(offset.is_some()) }
    }

    unsafe extern "C" fn stage(context: *mut c_void, index: usize) -> ArgumentStage {
        let state = unsafe { &mut *context.cast::<Self>() };
        let stage = &state.program.stages()[index];
        state.inputs = Some(stage.input_words().iter());
        ArgumentStage {
            domain: stage.domain,
            selection: stage.selection.map_or(0, |source| source.binding),
            has_selection: u32::from(stage.selection.is_some()),
            has_prefix: u32::from(stage.prefix.is_some()),
            operation: Node::runtime_operation(&stage.operation),
        }
    }

    unsafe extern "C" fn input(context: *mut c_void) -> ArgumentInput {
        let state = unsafe { &mut *context.cast::<Self>() };
        match state.inputs.as_mut().unwrap().next() {
            Some(&(binding, _)) => ArgumentInput { binding, present: 1 },
            None => ArgumentInput { binding: 0, present: 0 },
        }
    }

    unsafe extern "C" fn range(row: *const c_void) -> ArgumentRange {
        let (component, intervals) = unsafe { &*row.cast::<(usize, Vec<(Bits, Bits)>)>() };
        ArgumentRange { component: *component, intervals: Span::slice(intervals) }
    }

    unsafe extern "C" fn interval(row: *const c_void) -> ArgumentInterval {
        let (lower, upper) = unsafe { *row.cast::<(Bits, Bits)>() };
        ArgumentInterval { lower, upper }
    }
}

impl ExecutionPlan {
    #[doc(hidden)]
    pub fn prepare_arguments<'a, I>(&self, shapes: I, values: &[Value]) -> std::result::Result<Vec<u32>, String>
    where
        I: ExactSizeIterator<Item = (&'a Ty, u32, Option<u32>)>,
    {
        use ExecutionArgumentStatus as Status;

        let program = self;
        let layout = ArgumentLayout {
            buffers: Span::slice(program.buffers()),
            relations: Span::slice(program.length_requirements()),
            uniforms: Span::slice(program.uniforms()),
            stages: program.stages().len(),
            bytes: program.uniform_bytes(),
        };
        let count = shapes.len();
        let mut input = ExecutionArguments { program, shapes, words: Vec::new(), inputs: None };
        let result = unsafe {
            b_prepare_arguments(layout, count, Span::slice(values), ptr::from_mut(&mut input).cast(),
                ExecutionArguments::<I>::host())
        };
        let index = result.index;
        let message = match result.status {
            Status::Valid => return Ok(input.words),
            Status::DatasetCount => "设备调用的数据集数量不匹配".into(),
            Status::Layout => format!("绑定 {} 的数据布局与程序不一致", program.buffers()[index].name),
            Status::FixedCount => {
                let expected = &program.buffers()[index];
                format!("绑定 {} 的元素数不满足程序形状 {:?}", expected.name, expected.count)
            }
            Status::SameLength => {
                let (left, right) = program.length_requirements()[index];
                format!("程序 {} 的 same_length({}, {}) 不满足：实际元素数 {} 与 {}",
                    program.name(), program.buffers()[left].name, program.buffers()[right].name,
                    input.words[2 + left], input.words[2 + right])
            }
            Status::Selection => "where 实际谓词容量不能小于原始域容量".into(),
            Status::Tile => "tile 实际源容量不能小于阶段域容量".into(),
            Status::Compact => "compact 实际输入／谓词长度或输出容量不满足并行写入要求".into(),
            Status::Sort => "排序的实际输出容量不足以容纳输入域".into(),
            Status::Scan => "扫描的实际输出容量不满足输入域".into(),
            Status::CustomScan => "自定义扫描的实际输出容量不足以容纳输入域".into(),
            Status::CustomSegmentedReduce => "自定义分段归约的实际输出容量不足以容纳输入段".into(),
            Status::SegmentedReduce => "分段归约的实际输出容量不足以容纳输入段".into(),
            Status::UniformCount => format!("需要 {index} 个标量参数，实际 {}", values.len()),
            Status::UniformType => format!("参数 {} 的分量类型不匹配", program.uniforms()[index].name),
            Status::UniformRange => format!("参数 {} 的数值不满足统一值入口条件", program.uniforms()[index].name),
        };
        Err(message)
    }
}
