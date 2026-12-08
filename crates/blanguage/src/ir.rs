pub(crate) use execution as scalar_ranges;
use crate::ast::{Access, Target, TextureDimension};
use std::{collections::{BTreeMap, BTreeSet}, ffi::c_void, num::NonZeroU64};
#[cfg(feature = "compiler")]
mod origin;
#[cfg(feature = "compiler")]
pub use origin::{SourceOrigin, SourceDeclaration, DeclarationRepresentation, SourceSite, SourceSyntax, InlineSite, DomainSite, DomainTransition, ValueCodeEntry, GeneratedOrigin, GenerationReason, GenerationAnchor, IntegerKnownValueBasis, OperationOrigin, StageForBound, StageForIteration, ExpressionReuse, ReuseResult, LocalReadForward, IndexedStoreReadForward, InputReadForward, ReductionInputRole, ReductionInputReadForward, ReductionPartition, ReductionUniformOperation, EliminatedOperation};
#[cfg(feature = "compiler")]
pub(crate) use origin::SourceContext;
pub(crate) mod layout;
#[cfg(feature = "compiler")]
mod program_description;
pub(crate) mod properties;
#[cfg(feature = "compiler")]
pub(crate) use properties::{ReferenceNeed, ReferenceWalk, SourceMember, StorageMode, StorageNeed, StorageWalk, source_member, dataset_count, dataset_path, dataset_paths, dataset_indices, Host as DatasetPathTypeHost, DATASET_PATH_TYPES, PathHost, path_host, MemberHost, MemberIssue, member_host};
pub use layout::interface_layout_json;
#[doc(hidden)]
pub use layout::interface_layout_into;
#[cfg(feature = "compiler")]
pub(crate) use layout::ExpandedLayout;
mod external;
pub(crate) use external::DatasetBorrow;
#[cfg(feature = "compiler")]
pub use external::{ParameterOrigin, ArgumentOrigin};
pub use external::{
    Call, CallArgument, CallParameter, CallParameterKind, CallReference, CallStorage, CallTarget, FunctionBody, MemoryAccess, MemoryAlias,
};
pub(crate) mod execution {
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
    #[repr(C)]
    pub struct ReductionLayout {
        pub fields: Reduction,
        pub ty: Ty,
    }
    impl ReductionShape for ReductionLayout {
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
            let operation = wire::operation(&stage.operation);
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

    mod wire {
        //! Physical typed construction for the fixed B execution-plan format.
        use crate::codec::{
            ReadStatus,
            contracts::{self, Native, Read, Slot, Write},
        };
        use crate::ir::*;
        use std::collections::{BTreeMap, BTreeSet};

        use crate::codec::contracts::projected_record;

        projected_record!(Reduction,"codec.resource_plan::resource_write_reduction","codec.resource_plan::resource_read_reduction", {
            source: usize,
            source_word: u32,
            target: usize,
            target_word: u32,
        });

        projected_record!(ReductionSpec,"codec.resource_plan::resource_write_reduction_spec","codec.resource_plan::resource_read_reduction_spec", {
            fields: Reduction,
            ty: Ty,
            operator: CollectiveOperator,
        });

        projected_record!(SegmentedReduction,"codec.resource_plan::resource_write_segmented_reduction","codec.resource_plan::resource_read_segmented_reduction", {
            values: ReductionSpec,
            head_word: u32,
            count: PrefixCount,
        });

        projected_record!(Scan,"codec.resource_plan::resource_write_scan","codec.resource_plan::resource_read_scan", {
            values: Reduction,
            ty: Ty,
            operator: CollectiveOperator,
            head_word: Option<u32>,
        });

        projected_record!(Compaction,"codec.resource_plan::resource_write_compaction","codec.resource_plan::resource_read_compaction", {
            source: usize,
            flags: usize,
            flag_word: u32,
            target: usize,
            count: usize,
            count_word: u32,
        });

        projected_record!(Sorting,"codec.resource_plan::resource_write_sorting","codec.resource_plan::resource_read_sorting", {
            source: usize,
            keys: Vec<(u32, Scalar, SortOrder)>,
            target: usize,
        });

        projected_record!(ReductionLayout,"codec.resource_plan::resource_write_reduction_layout","codec.resource_plan::resource_read_reduction_layout", {
            fields: Reduction,
            ty: Ty,
        });

        projected_record!(CustomScan<ReductionLayout>,"codec.resource_plan::resource_write_custom_scan","codec.resource_plan::resource_read_custom_scan", {
            values: ReductionLayout,
            head_word: Option<u32>,
        });

        projected_record!(CustomSegmentedReduction<ReductionLayout>,"codec.resource_plan::resource_write_custom_segmented_reduction","codec.resource_plan::resource_read_custom_segmented_reduction", {
            values: ReductionLayout,
            head_word: u32,
            count: PrefixCount,
        });

        projected_record!(Selection,"codec.resource_plan::resource_write_selection","codec.resource_plan::resource_read_selection", {
            binding: usize,
            word: u32,
        });

        projected_record!(@ [],ExecutionStage,"codec.resource_plan::resource_write_execution_stage","codec.resource_plan::resource_read_execution_stage", {
            domain: usize,
            prefix: Option<PrefixCount>,
            selection: Option<Selection>,
            operation: Operation<ReductionLayout>,
            reads: Vec<usize>,
            writes: Vec<usize>,
            write_regions: BTreeMap<usize, BTreeSet<(u32, u32)>>,
            prefix_guarantees: Vec<PrefixRelation>,
            element_guarantees: Vec<ElementFact>,
            inputs: BTreeSet<(usize, u32)>,
            tile_scope: bool,
            width: u32,
            shared_bytes: u64,
        },{ texture_slots: Vec::new() });

        projected_record!(ExecutionPlan,"codec.resource_plan::resource_write_execution_plan","codec.resource_plan::resource_read_execution_plan", {
            interface: ProgramLayout,
            stages: Vec<ExecutionStage>,
            indirect_buffer: usize,
            auxiliary_buffers: usize,
            native_frame: Option<u32>,
        });


        unsafe extern "C" {
            #[link_name = "codec.resource_plan::resource_write_plan_tag"]
            fn write_plan_tag(output: Slot, tag: u32, append: unsafe extern "C" fn(Slot, *const u8, usize));
        }

        macro_rules! plan_native_tag {
            ($ty:ty, $empty:ident, $read:literal) => {
                const _: () = {
                    unsafe extern "C" {
                        #[link_name = $read]
                        fn read_tag(input: contracts::Bytes, position: *mut usize, output: Slot) -> ReadStatus;
                    }
                    impl Native for $ty {
                        fn empty() -> Self { Self::$empty }
                        unsafe fn write(&self, output: Slot) {
                            unsafe { write_plan_tag(output, *self as u32, contracts::append) };
                        }
                        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                            let (bytes, position) = unsafe { contracts::input(context) };
                            unsafe { read_tag(bytes, position, contracts::slot(output)) }
                        }
                    }
                };
                contracts::codec!($ty);
            };
        }
        plan_native_tag!(SortOrder, Ascending, "codec.resource_plan::resource_read_sort_order");
        plan_native_tag!(CollectiveOperator, Sum, "codec.resource_plan::resource_read_collective_operator");

        type PlanOperation = Operation<ReductionLayout>;
        const PLAN_PAYLOAD: usize = std::mem::align_of::<PlanOperation>();

        #[repr(C)]
        struct Writer {
            reduce: Write,
            custom_reduce: Write,
            custom_scan: Write,
            custom_segmented_reduce: Write,
            segmented_reduce: Write,
            scan_exclusive: Write,
            compact: Write,
            stable_sort: Write,
        }

        #[repr(C)]
        struct Reader {
            reduce: Read,
            custom_reduce: Read,
            custom_scan: Read,
            custom_segmented_reduce: Read,
            segmented_reduce: Read,
            scan_exclusive: Read,
            compact: Read,
            stable_sort: Read,
        }

        const WRITE_OPERATION: Writer = Writer {
            reduce: contracts::write_value::<ReductionSpec>,
            custom_reduce: contracts::write_value::<ReductionLayout>,
            custom_scan: contracts::write_value::<CustomScan<ReductionLayout>>,
            custom_segmented_reduce: contracts::write_value::<CustomSegmentedReduction<ReductionLayout>>,
            segmented_reduce: contracts::write_value::<SegmentedReduction>,
            scan_exclusive: contracts::write_value::<Scan>,
            compact: contracts::write_value::<Compaction>,
            stable_sort: contracts::write_value::<Sorting>,
        };

        unsafe extern "C" fn read_payload<T: Native>(context: Slot, output: Slot) -> ReadStatus {
            let mut value = T::empty();
            let status = unsafe { T::read(context, &mut value) };
            if status == ReadStatus::Success {
                unsafe { output.cast::<T>().write(value) };
            }
            status
        }

        const READ_OPERATION: Reader = Reader {
            reduce: read_payload::<ReductionSpec>,
            custom_reduce: read_payload::<ReductionLayout>,
            custom_scan: read_payload::<CustomScan<ReductionLayout>>,
            custom_segmented_reduce: read_payload::<CustomSegmentedReduction<ReductionLayout>>,
            segmented_reduce: read_payload::<SegmentedReduction>,
            scan_exclusive: read_payload::<Scan>,
            compact: read_payload::<Compaction>,
            stable_sort: read_payload::<Sorting>,
        };

        unsafe extern "C" {
            #[link_name = "codec.resource_plan::resource_write_operation"]
            fn write_operation(source: contracts::Address, payload_offset: usize, output: Slot, host: Writer,
                append: unsafe extern "C" fn(Slot, *const u8, usize));
            #[link_name = "codec.resource_plan::resource_read_operation"]
            fn read_operation(input: contracts::Bytes, position: *mut usize, context: Slot,
                output: Slot, payload_offset: usize, host: Reader) -> ReadStatus;
        }

        impl Native for PlanOperation {
            fn empty() -> Self { Self::Map }

            unsafe fn write(&self, output: Slot) {
                unsafe { write_operation(contracts::address(self), PLAN_PAYLOAD, output, WRITE_OPERATION, contracts::append) };
            }

            unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                let (bytes, position) = unsafe { contracts::input(context) };
                let mut operation = std::mem::MaybeUninit::<Self>::uninit();
                let status = unsafe {
                    read_operation(bytes, position, context, operation.as_mut_ptr().cast(), PLAN_PAYLOAD, READ_OPERATION)
                };
                if status == ReadStatus::Success {
                    *output = unsafe { operation.assume_init() };
                }
                status
            }
        }
        contracts::codec!(Operation<ReductionLayout>);

        #[cfg(feature = "compiler")]
        mod projection {
            use super::*;
            use std::mem::{align_of, offset_of, MaybeUninit};

            #[repr(C)]
            struct Projection {
                source_payload: usize,
                target_payload: usize,
                source_ty: usize,
                target_ty: usize,
                source_scan_head: usize,
                target_scan_head: usize,
                source_segment_tail: usize,
                target_segment_tail: usize,
            }

            type CopyPayload = unsafe extern "C" fn(contracts::Address, Slot);

            #[repr(C)]
            struct Copies {
                reduce: CopyPayload,
                segmented_reduce: CopyPayload,
                scan_exclusive: CopyPayload,
                compact: CopyPayload,
                stable_sort: CopyPayload,
                ty: CopyPayload,
                optional_word: CopyPayload,
            }

            const LAYOUT: Projection = Projection {
                source_payload: align_of::<Operation>(),
                target_payload: PLAN_PAYLOAD,
                source_ty: offset_of!(CustomReduction, ty),
                target_ty: offset_of!(ReductionLayout, ty),
                source_scan_head: offset_of!(CustomScan<CustomReduction>, head_word),
                target_scan_head: offset_of!(CustomScan<ReductionLayout>, head_word),
                source_segment_tail: offset_of!(CustomSegmentedReduction<CustomReduction>, head_word),
                target_segment_tail: offset_of!(CustomSegmentedReduction<ReductionLayout>, head_word),
            };

            unsafe extern "C" fn clone_payload<T: Clone>(source: contracts::Address, output: Slot) {
                let value = unsafe { (&*source.cast::<T>()).clone() };
                unsafe { output.cast::<T>().write(value) };
            }

            const COPIES: Copies = Copies {
                reduce: clone_payload::<ReductionSpec>,
                segmented_reduce: clone_payload::<SegmentedReduction>,
                scan_exclusive: clone_payload::<Scan>,
                compact: clone_payload::<Compaction>,
                stable_sort: clone_payload::<Sorting>,
                ty: clone_payload::<Ty>,
                optional_word: clone_payload::<Option<u32>>,
            };

            unsafe extern "C" {
                #[link_name = "codec.resource_plan::project_execution_operation"]
                fn project_operation(output: Slot, source: contracts::Address, layout: Projection, host: Copies);
            }

            pub(in crate::ir::execution) fn operation(source: &Operation) -> PlanOperation {
                let mut output = MaybeUninit::<PlanOperation>::uninit();
                unsafe {
                    project_operation(output.as_mut_ptr().cast(), contracts::address(source), LAYOUT, COPIES);
                    output.assume_init()
                }
            }
        }

        #[cfg(feature = "compiler")]
        pub(super) use projection::operation;
    }
}
pub use execution::{
    DeviceRequirements, ElementRange, ElementFact, ExecutionPlan, ExecutionStage, ProgramInterface, ProgramLayout,
    ReductionLayout,
};
mod atomic;
pub use atomic::{Atomic, AtomicOp, MemoryOrder};

pub type Reg = usize;
pub type Bits = u64;
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
#[repr(u8)]
pub enum Scalar {
    F32,
    U32,
    I32,
    Bool,
    U64,
    I64,
    F64,
    U8,
    I8,
    U16,
    I16,
}
impl Scalar {
    pub const fn name(self) -> &'static str {
        match self {
            Self::F32 => "f32",
            Self::F64 => "f64",
            Self::U32 => "u32",
            Self::I32 => "i32",
            Self::Bool => "bool",
            Self::U64 => "u64",
            Self::I64 => "i64",
            Self::U8 => "u8",
            Self::I8 => "i8",
            Self::U16 => "u16",
            Self::I16 => "i16",
        }
    }
    pub const fn size(self) -> u32 {
        match self {
            Self::U8 | Self::I8 => 1,
            Self::U16 | Self::I16 => 2,
            Self::F32 | Self::U32 | Self::I32 | Self::Bool => 4,
            Self::U64 | Self::I64 | Self::F64 => 8,
        }
    }
    pub const fn align(self) -> u32 {
        self.size()
    }
    pub const fn is_signed(self) -> bool {
        matches!(self, Self::I8 | Self::I16 | Self::I32 | Self::I64)
    }
    pub const fn is_integer(self) -> bool {
        !self.is_float() && !matches!(self, Self::Bool)
    }
    pub const fn is_float(self) -> bool {
        matches!(self, Self::F32 | Self::F64)
    }
    pub const fn bit_width(self) -> u32 {
        self.size() * 8
    }
    pub const fn bit_mask(self) -> Bits {
        self.truncate(Bits::MAX)
    }
    pub const fn order_bias(self) -> Bits {
        if self.is_signed() { 1 << (self.bit_width() - 1) } else { 0 }
    }
    pub const fn truncate(self, bits: Bits) -> Bits {
        bits & (Bits::MAX >> (64 - self.bit_width()))
    }
    /// The actual ordered interval and fixed raw bits must imply the required set.
    pub fn covers_range(self, range: (Bits, Bits), known_bits: (Bits, Bits), intervals: &[(Bits, Bits)], required_bits: (Bits, Bits)) -> bool {
        scalar_ranges::covers(self, range, known_bits, intervals, required_bits)
    }
    pub const fn signed(self, bits: Bits) -> i64 {
        let shift = 64 - self.bit_width();
        ((bits << shift) as i64) >> shift
    }
}
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub struct Variant {
    pub name: String,
    pub discriminant: u32,
    pub ty: Box<Ty>,
}
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub struct CFunctionType {
    pub result: crate::ast::TypeName,
    pub parameters: Vec<(crate::ast::Access, crate::ast::TypeName)>,
    pub contracts: Vec<crate::ast::ContractPredicate>,
}
#[cfg(feature = "compiler")]
#[repr(C)]
struct VariantLayout {
    size: u64,
    alignment: u32,
}

#[repr(C)]
struct VectorLayout {
    size: u64,
    alignment: u32,
}

#[repr(C)]
pub(crate) struct ArrayLayout {
    pub(crate) size: u64,
    pub(crate) stride: u64,
}

#[cfg(feature = "compiler")]
#[repr(C)]
struct FieldPlacement {
    offset: u64,
    end: u64,
    alignment: u32,
}

unsafe extern "C" {
    #[cfg(feature = "compiler")]
    #[link_name = "codec.type_layout::place"]
    fn place_field(size: u32, alignment: u32, field_size: u32, field_alignment: u32) -> FieldPlacement;
    #[cfg(feature = "compiler")]
    #[link_name = "codec.type_layout::natural_size"]
    fn natural_record_size(size: u32, alignment: u32) -> u64;
    #[link_name = "codec.type_layout::task_wait_size"]
    fn task_wait_size(size: u32, alignment: u32, sources: usize) -> u64;
    #[cfg(feature = "compiler")]
    #[link_name = "codec.type_layout::task_completion"]
    fn task_completion_layout(size: u32, alignment: u32, header_size: u32, header_alignment: u32) -> FieldPlacement;
    #[link_name = "codec.type_layout::vector"]
    fn vector_layout(scalar_size: u32, scalar_alignment: u32, count: u64) -> VectorLayout;
    #[link_name = "codec.type_layout::fixed_array"]
    pub(crate) fn fixed_array_layout(element_size: u32, alignment: u32, count: u32) -> ArrayLayout;
    #[cfg(feature = "compiler")]
    #[link_name = "codec.type_layout::tagged_variant"]
    fn tagged_variant_layout(payload_size: u32, payload_alignment: u32) -> VariantLayout;
}

#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub struct Ty {
    pub name: String,
    pub arguments: Vec<Ty>,
    pub values: Vec<u32>,
    pub size: u32,
    pub align: u32,
    pub components: Vec<(Scalar, u32)>,
    pub fields: Vec<(String, u32, Box<Ty>)>,
    pub view: Option<Box<Ty>>,
    pub array: Option<Box<Ty>>,
    pub enumeration: bool,
    pub result: bool,
    pub variants: Vec<Variant>,
    pub dataset: Option<Box<crate::ast::TypeName>>,
    pub cleanup: Option<String>,
    pub function: Option<Box<CFunctionType>>,
}
impl Ty {
    pub(crate) fn syntax(&self) -> crate::ast::TypeName { crate::codec::types::syntax(self) }
    pub(crate) fn task_result(&self) -> Option<&Self> {
        if self.name.starts_with("task<") { self.arguments.first() } else { None }
    }
    pub(crate) fn task(result: Self) -> Self {
        let mut ty=Self::scalar(Scalar::U64);
        ty.name=format!("task<{}>",result.name);
        ty.arguments.push(result);
        ty
    }
    pub(crate) const TASK_COMPLETION: &'static str = "__blink_task_completion";
    pub(crate) const TASK_RETURN_SOURCE: &'static str = "__blink_task_return_source";
    #[cfg(feature = "compiler")]
    pub(crate) fn task_components(&self) -> Vec<usize> {
        properties::task_components(self)
    }
    pub(crate) fn task_return_layout(components:&[usize]) -> Self {
        let mut ty=Self::unit();
        ty.name=Self::TASK_RETURN_SOURCE.into();
        ty.align=Scalar::U32.align();
        ty.size=unsafe { task_wait_size(0, ty.align, components.len()) } as u32;
        ty.components=properties::vector_slots(Scalar::U32, components.len());
        ty
    }
    #[cfg(feature = "compiler")]
    pub(crate) fn task_wait_layout(&self) -> Option<Self> {
        self.task_wait_layout_for_sources(self.task_components().len())
    }
    #[cfg(feature = "compiler")]
    pub(crate) fn task_wait_layout_for_sources(&self, sources: usize) -> Option<Self> {
        let size=unsafe { task_wait_size(self.size, self.align, sources) };
        let size=u32::try_from(size).ok()?;
        let mut ty=self.clone();
        ty.size=size;
        ty.components.reserve(sources);
        properties::append_linear_slots(&mut ty.components, self.size, Scalar::U32, sources);
        Some(ty)
    }
    pub const TASK_COMPLETION_STATUS:u32=0;
    pub const TASK_COMPLETION_PENDING:u32=0;
    pub const TASK_COMPLETION_SUCCESS:u32=1;
    pub const TASK_COMPLETION_FAILED:u32=2;
    pub const TASK_COMPLETION_EXTENT:u32=4;
    pub const TASK_COMPLETION_PAYLOAD:u32=8;
    #[cfg(feature = "compiler")]
    pub(crate) fn task_completion(&self) -> Option<Self> {
        self.task_wait_layout()?.task_completion_storage()
    }
    #[cfg(feature = "compiler")]
    pub(crate) fn task_completion_storage(&self) -> Option<Self> {
        let header=Self::TASK_COMPLETION_PAYLOAD+Scalar::U32.size();
        let placement=unsafe { task_completion_layout(self.size, self.align, header, Scalar::U32.align()) };
        let size=u32::try_from(placement.end).ok()?;
        let payload=placement.offset as u32;
        let mut ty=Self::unit();
        ty.name=Self::TASK_COMPLETION.into();
        ty.align=placement.alignment;
        ty.size=size;
        ty.components.extend([
            (Scalar::U32,Self::TASK_COMPLETION_STATUS),
            (Scalar::U32,Self::TASK_COMPLETION_EXTENT),
            (Scalar::U32,Self::TASK_COMPLETION_PAYLOAD),
        ]);
        ty.components.extend(self.components.iter().map(|&(scalar,word)|(scalar,payload+word)));
        ty.fields.push(("result".into(),payload,Box::new(self.clone())));
        Some(ty)
    }
    pub fn task_completion_payload(&self) -> (u32,&Self) {
        let (_,offset,ty)=&self.fields[0];
        (*offset,ty)
    }
    #[cfg(feature = "compiler")]
    pub(crate) fn append_field_layout(&mut self, field: &Self) -> Option<u32> {
        let offset = self.place_field_layout(field)?;
        self.components.extend(field.components.iter().map(|&(scalar, word)| (scalar, offset + word)));
        Some(offset)
    }
    #[cfg(feature = "compiler")]
    pub(crate) fn place_field_layout(&mut self, field: &Self) -> Option<u32> {
        // Bound field types carry nonzero alignment.
        let placement = unsafe { place_field(self.size, self.align, field.size, field.align) };
        self.size = u32::try_from(placement.end).ok()?;
        self.align = placement.alignment;
        Some(placement.offset as u32)
    }
    #[cfg(feature = "compiler")]
    pub(crate) fn finish_record_layout(&mut self) -> Option<()> {
        let size = unsafe { natural_record_size(self.size, self.align) };
        self.size = u32::try_from(size).ok()?;
        Some(())
    }
    #[cfg(feature = "compiler")]
    pub(crate) fn task_start_error(input: Self) -> Option<Self> {
        let mut ty = Self::task_start_error_layout(input)?;
        ty.fill_components();
        Some(ty)
    }
    #[cfg(feature = "compiler")]
    pub(crate) fn task_start_error_layout(input: Self) -> Option<Self> {
        let mut ty = Self::scalar(Scalar::U32);
        ty.name = format!("task_start_error<{}>", input.name);
        let offset = ty.place_field_layout(&input)?;
        ty.components.clear();
        ty.finish_record_layout()?;
        ty.fields = vec![
            ("code".into(), 0, Box::new(Self::scalar(Scalar::U32))),
            ("input".into(), offset, Box::new(input.clone())),
        ];
        ty.arguments.push(input);
        Some(ty)
    }
    // A variant, a user-owned value and a task have presence on the value itself.
    #[cfg(feature = "compiler")]
    pub(crate) fn has_owned_presence(&self) -> bool {
        self.has_variants() || self.cleanup.is_some() || self.task_result().is_some()
    }
    /// A task packet stores the ordinary ABI field, marked read when its Frame data stays owned by the caller.
    pub const TASK_READ_FIELD_PREFIX: &'static str = "read:";
    pub const TASK_BORROWED_DATASET_PREFIX: &'static str = "borrow:dataset:";
    pub const TASK_OWNED_REFERENCE_PREFIX: &'static str = "owned-reference:";

    pub fn contains_dataset(&self) -> bool {
        properties::contains(self, properties::Query::Dataset)
    }

    /// Independently present owners within a task's actual output position.
    pub fn task_output_owners(&self) -> Vec<(u32, &Self)> {
        properties::task_output_owners(self)
    }
    pub fn owns_resources(&self) -> bool {
        properties::contains(self, properties::Query::Resources)
    }
    #[cfg(feature = "compiler")]
    pub(crate) fn aggregate_len(&self) -> usize {
        if self.array.is_some() {
            self.values[0] as usize
        } else {
            self.fields.len()
        }
    }
    pub(crate) fn aggregate_part(&self, index: usize) -> (u32, &Self) {
        if let Some(element) = &self.array {
            (
                index as u32 * align_up(element.size, element.align),
                element,
            )
        } else {
            (self.fields[index].1, &self.fields[index].2)
        }
    }
    pub fn owned(payload: Self, cleanup: String) -> Self {
        Self {name:format!("owned<{},{}>",payload.name,cleanup),arguments:vec![payload.clone()],values:Vec::new(),size:payload.size,align:payload.align,components:payload.components.clone(),fields:vec![("value".into(),0,Box::new(payload))],view:None,array:None,enumeration:false,result:false,variants:Vec::new(),dataset:None,cleanup:Some(cleanup),function:None}
    }
    pub fn owned_dataset(element: crate::ast::TypeName, count: Option<u32>) -> Self {
        Self {
            name: format!(
                "dataset<{}{}>",
                crate::ast::type_name(&element),
                count.map(|v| format!(",{v}")).unwrap_or_default()
            ),
            arguments: Vec::new(),
            values: count.into_iter().collect(),
            size: 8,
            align: 4,
            components: vec![(Scalar::U32, 0), (Scalar::U32, 4)],
            fields: Vec::new(),
            view: None,
            array: None,
            enumeration: false,
            result: false,
            variants: Vec::new(),
            dataset: Some(Box::new(element)), cleanup: None, function: None,
        }
    }
    #[cfg(feature = "compiler")]
    pub fn result(ok: Self, error: Self) -> Option<Self> {
        let mut ty = Self::result_layout(ok, error)?;
        ty.fill_components();
        Some(ty)
    }
    #[cfg(feature = "compiler")]
    pub(crate) fn result_layout(ok: Self, error: Self) -> Option<Self> {
        let name = format!("result<{},{}>", ok.name, error.name);
        let arguments = vec![ok.clone(), error.clone()];
        let variants = vec![
            Variant { name: "Ok".into(), discriminant: 0, ty: Box::new(ok) },
            Variant { name: "Err".into(), discriminant: 1, ty: Box::new(error) },
        ];
        Self::variant_layout(name, arguments, Vec::new(), Scalar::Bool, variants).map(|mut ty| { ty.result = true; ty })
    }
    #[cfg(feature = "compiler")]
    pub fn variant(name: String, arguments: Vec<Self>, values: Vec<u32>, tag: Scalar, variants: Vec<Variant>) -> Option<Self> {
        let mut ty = Self::variant_layout(name, arguments, values, tag, variants)?;
        ty.fill_components();
        Some(ty)
    }
    #[cfg(feature = "compiler")]
    pub(crate) fn variant_layout(name: String, arguments: Vec<Self>, values: Vec<u32>, tag: Scalar, variants: Vec<Variant>) -> Option<Self> {
        let (payload_size, payload_alignment) = variants.iter().fold((0, 0), |(size, align), variant| {
            (size.max(variant.ty.size), align.max(variant.ty.align))
        });
        let layout = unsafe { tagged_variant_layout(payload_size, payload_alignment) };
        let size = u32::try_from(layout.size).ok()?;
        let align = layout.alignment;
        Some(Self {
            name, arguments, values, size, align,
            components: vec![(tag, 0)],
            fields: Vec::new(), view: None, array: None, enumeration: false, result: false,
            variants, dataset: None, cleanup: None, function: None,
        })
    }
    /// Materialize the scalar value slots along inline storage. A view already
    /// has its own slots, and its referenced storage stays in layout form.
    #[doc(hidden)]
    pub fn complete_value_layout(&mut self) {
        layout::fill_value_slots(self, true);
    }

    #[cfg(feature = "compiler")]
    pub(crate) fn fill_components(&mut self) {
        layout::fill_value_slots(self, false);
    }

    /// Compare the referenced storage with actual storage, whose derived
    /// array, record and variant slots may already have been materialized.
    pub fn same_layout(&self, other: &Self) -> bool {
        layout::same_layout(self, other)
    }
    pub fn has_variants(&self) -> bool { !self.variants.is_empty() }
    pub(crate) fn variant_tag(&self, bits: u32) -> u32 {
        if self.components[0].0 == Scalar::Bool { u32::from(bits != 0) } else { bits }
    }
    pub(crate) fn variant_payload_offset(&self) -> u32 {
        // The four-byte tag occupies the first aligned block.
        self.align
    }
    #[cfg(feature = "compiler")]
    pub(crate) fn zero_valid(&self)->bool { properties::zero_valid(self) }
    pub fn unit() -> Self {
        Self {
            name: "void".into(),
            arguments: Vec::new(),
            values: Vec::new(),
            size: 0,
            align: 1,
            components: Vec::new(),
            fields: Vec::new(),
            view: None,
            array: None,
            enumeration: false,
            result: false,
            variants: Vec::new(),
            dataset: None, cleanup: None, function: None,
        }
    }
    pub fn scalar(s: Scalar) -> Self {
        Self {
            name: s.name().into(),
            arguments: Vec::new(),
            values: Vec::new(),
            size: s.size(),
            align: s.align(),
            components: vec![(s, 0)],
            fields: Vec::new(),
            view: None,
            array: None,
            enumeration: false,
            result: false,
            variants: Vec::new(),
            dataset: None, cleanup: None, function: None,
        }
    }
    pub fn vector(s: Scalar, n: usize) -> Self {
        if n == 1 {
            return Self::scalar(s);
        }
        let layout = unsafe { vector_layout(s.size(), s.align(), n as u64) };
        Self {
            name: match s {
                Scalar::F32 => format!("float{n}"),
                Scalar::U32 => format!("uint{n}"),
                Scalar::I32 => format!("int{n}"),
                Scalar::Bool => format!("bool{n}"),
                _ => format!("{}x{n}", s.name()),
            },
            arguments: Vec::new(),
            values: Vec::new(),
            size: layout.size as u32,
            align: layout.alignment,
            components: properties::vector_slots(s, n),
            fields: Vec::new(),
            view: None,
            array: None,
            enumeration: false,
            result: false,
            variants: Vec::new(),
            dataset: None, cleanup: None, function: None,
        }
    }
    pub fn matrix(rows: usize, columns: usize) -> Self {
        let row = Self::vector(Scalar::F32, columns);
        let layout = unsafe { fixed_array_layout(row.size, row.align, rows as u32) };
        let mut ty = Self::unit();
        ty.name = format!("float{rows}x{columns}");
        ty.size = layout.size as u32;
        ty.align = row.align;
        ty.fields = properties::matrix_fields(&row, rows, layout.stride as u32);
        layout::fill_value_slots(&mut ty, false);
        ty
    }
    pub fn matrix_shape(&self) -> Option<(usize, usize)> {
        let name = crate::ir::layout::Builtin::recognize(&self.name);
        (name.layout() == layout::BuiltinLayout::Matrix)
            .then_some((name.rows as usize, name.columns as usize))
    }
    pub fn builtin(name: &str) -> Option<Self> {
        Self::from_builtin(crate::ir::layout::Builtin::recognize(name))
    }
    pub(crate) fn from_builtin(builtin: crate::ir::layout::Builtin) -> Option<Self> {
        use layout::BuiltinLayout;
        match builtin.layout() {
            BuiltinLayout::Scalar | BuiltinLayout::Vector =>
                Some(Self::vector(builtin.scalar(), builtin.columns as usize)),
            BuiltinLayout::Matrix => Some(Self::matrix(builtin.rows as usize, builtin.columns as usize)),
            BuiltinLayout::Address => {
                let mut ty = Self::scalar(Scalar::U64);
                ty.name = "address".into();
                Some(ty)
            }
            BuiltinLayout::Handle => {
                let mut ty = Self::vector(Scalar::U32, 2);
                ty.name = "handle".into();
                Some(ty)
            }
            BuiltinLayout::RayHit => Some(Self::ray_hit()),
            BuiltinLayout::None => None,
        }
    }
    fn ray_hit() -> Self {
        let mut ty = Self::unit();
        ty.name = "RayHit".into();
        let shape = properties::ray_hit_fields(&mut ty);
        ty.size = shape.size as u32;
        ty.align = shape.alignment;
        layout::fill_value_slots(&mut ty, false);
        ty
    }
    pub fn is_address(&self) -> bool {
        crate::ir::layout::Builtin::recognize(&self.name).kind == crate::ir::layout::Kind::Address
    }
    pub fn is_handle(&self) -> bool {
        crate::ir::layout::Builtin::recognize(&self.name).kind == crate::ir::layout::Kind::Handle
    }
    pub fn is_c_function(&self) -> bool {
        self.function.is_some()
    }
    pub fn is_numeric(&self) -> bool { properties::numeric(self) }
    pub fn contains_arrays(&self) -> bool { properties::contains(self, properties::Query::Arrays) }
    pub fn contains_views(&self) -> bool { properties::contains(self, properties::Query::Views) }
    pub fn contains_borrows(&self) -> bool { properties::contains(self, properties::Query::Borrows) }
    /// Borrow-bearing values in this layout, without following their pointees.
    #[cfg(feature = "compiler")]
    pub(crate) fn borrow_fields(&self) -> Vec<(u32, &Ty)> { properties::borrows(self) }
    /// 全部可能的view字段，仅用于类型能力；重叠载荷不同时活动。
    pub fn view_fields(&self) -> Vec<(u32, &Ty)> { crate::codec::types::view_fields(self) }
    /// 只遍历本条记录的实际活动载荷，引用子存储由其自身类型和所有者处理。
    pub fn visit_view_fields<'a>(&'a self, words:&[u32], field:impl FnMut(u32,&'a Ty))->Result<(),String> {
        crate::codec::types::visit_view_fields(self,words,field)
    }
    /// 已编译逻辑参数按真实字节位置借用同一声明字段；不改写物理根类型。
    pub fn field_layout_at(&self, offset: u32, expected: &Ty) -> Option<&Ty> {
        properties::field_layout_at(self, offset, expected)
    }
    pub fn field(&self, path: &str) -> Option<(u32, &Ty)> {self.field_in(path,None)}
    /// 与field共用声明路径，在绑定原生引用时同时选择实际活动分支。
    pub fn field_at(&self,path:&str,words:&[u32])->Option<(u32,&Ty)> {self.field_in(path,Some(words))}
    fn field_in(&self, path: &str, words: Option<&[u32]>) -> Option<(u32, &Ty)> {
        properties::field(self, path, words)
    }
}
#[derive(Clone, Debug)]
pub struct Buffer {
    pub name: String,
    pub access: Access,
    pub ty: Ty,
    pub stride: u32,
    pub count: Option<u32>,
}
#[derive(Clone, Debug)]
pub struct Uniform {
    pub name: String,
    pub ty: Ty,
    pub offset: u32,
    /// Integer component index and its allowed intervals in the scalar's ordered encoding.
    pub ranges: Vec<(usize, Vec<(Bits, Bits)>)>,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
#[repr(u8)]
pub enum Comparison {
    Equal,
    NotEqual,
    Less,
    Greater,
    LessEqual,
    GreaterEqual,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
#[repr(u8)]
pub enum UnaryOp {
    FloatNegate,
    SignedNegate,
    UnsignedNegate,
    LogicalNot,
    BitNot,
    Bitcast,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
#[repr(u32)]
pub enum BinaryOp {
    FAdd,
    FSub,
    FMul,
    FDiv,
    IAdd,
    ISub = 5,
    IMul,
    Compare(Comparison) = 7,
    And,
    Or,
    Xor,
    ShiftLeft,
    ShiftRightLogical,
    ShiftRightArithmetic,
}
impl BinaryOp {
    pub fn from_source(op: &str, scalar: Scalar) -> Option<Self> {
        use BinaryOp::*;
        Some(match op {
            "+" => {
                if scalar.is_float() {
                    FAdd
                } else {
                    IAdd
                }
            }
            "-" => {
                if scalar.is_float() {
                    FSub
                } else {
                    ISub
                }
            }
            "*" => {
                if scalar.is_float() {
                    FMul
                } else {
                    IMul
                }
            }
            "/" if scalar.is_float() => FDiv,
            "==" => Compare(Comparison::Equal),
            "!=" => Compare(Comparison::NotEqual),
            "<" => Compare(Comparison::Less),
            ">" => Compare(Comparison::Greater),
            "<=" => Compare(Comparison::LessEqual),
            ">=" => Compare(Comparison::GreaterEqual),
            "&" => And,
            "|" => Or,
            "^" => Xor,
            "<<" => ShiftLeft,
            ">>" => {
                if scalar.is_signed() {
                    ShiftRightArithmetic
                } else {
                    ShiftRightLogical
                }
            }
            _ => return None,
        })
    }
}
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum IntegerDivisor {
    Constant(NonZeroU64),
    /// 当前控制域内已证明非零的整数 SSA 值；不得移出该证明成立的控制流。
    Value(Reg),
}
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum IntegerDivisionOp {
    Quotient,
    Remainder,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u32)]
pub enum IntegerDivisionResult {
    Quotient(Reg),
    Remainder(Reg),
    Both { quotient: Reg, remainder: Reg },
}
impl IntegerDivisionResult {
    pub fn quotient(self) -> Option<Reg> {
        match self {
            Self::Quotient(r) | Self::Both { quotient: r, .. } => Some(r),
            Self::Remainder(_) => None,
        }
    }
    pub fn remainder(self) -> Option<Reg> {
        match self {
            Self::Remainder(r) | Self::Both { remainder: r, .. } => Some(r),
            Self::Quotient(_) => None,
        }
    }
    pub fn from_parts(quotient: Option<Reg>, remainder: Option<Reg>) -> Option<Self> {
        match (quotient, remainder) {
            (Some(quotient), Some(remainder)) => Some(Self::Both {
                quotient,
                remainder,
            }),
            (Some(r), None) => Some(Self::Quotient(r)),
            (None, Some(r)) => Some(Self::Remainder(r)),
            (None, None) => None,
        }
    }
    pub fn outputs(self) -> impl Iterator<Item = (IntegerDivisionOp, Reg)> {
        self.quotient()
            .map(|r| (IntegerDivisionOp::Quotient, r))
            .into_iter()
            .chain(self.remainder().map(|r| (IntegerDivisionOp::Remainder, r)))
    }
    pub fn map(&mut self, f: &impl Fn(Reg) -> Reg) {
        match self {
            Self::Quotient(r) | Self::Remainder(r) => *r = f(*r),
            Self::Both {
                quotient,
                remainder,
            } => {
                *quotient = f(*quotient);
                *remainder = f(*remainder);
            }
        }
    }
}
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
#[repr(u8)]
pub enum MathOp {
    Abs,
    Floor,
    Sin,
    Cos,
    Pow,
    Exp,
    Log,
    Exp2,
    Log2,
    Sqrt,
    Min,
    Max,
    Ceil,
}
impl MathOp {
    pub fn from_source(name: &str) -> Option<Self> { crate::codec::types::SourceMath::recognize(name).operation() }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum ElementStride {
    Constant(u64),
    Value([Reg; 2]),
}
#[derive(Clone, Debug)]
pub enum IndexedSource {
    Data {
        binding: usize,
        index: Reg,
    },
    View {
        address: [Reg; 2],
        index: Reg,
        stride: ElementStride,
    },
    Pointer {
        address: [Reg; 2],
        index: Reg,
        stride: u32,
        aliases: Vec<MemoryAlias>,
    },
    Tile {
        tile: usize,
        index: Reg,
    },
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum TextureReadWidth {
    Byte = 1,
    Half = 2,
    Word = 4,
}

#[derive(Clone, Copy, Debug)]
pub struct TextureSource {
    pub binding: usize,
    pub element: Option<Reg>,
    /// 普通CPU形参借用的原BufferAddress列表；绑定入口由原范围参数表提供。
    pub parameter: Option<Reg>,
}
// The sampled variants retain the dimension words in existing execution images.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u32)]
pub enum TextureBindingKind {
    Sampled2D = 2,
    Sampled3D = 3,
    Storage2D = 4,
}

#[derive(Clone, Debug)]
pub struct TextureBinding {
    pub name: String,
    pub count: Option<u32>,
    pub kind: TextureBindingKind,
    pub format: Option<crate::ast::TextureFormat>,
}
impl TextureBinding {
    pub fn writable(&self) -> bool {
        self.kind == TextureBindingKind::Storage2D
    }
    pub fn dimension(&self) -> TextureDimension {
        match self.kind {
            TextureBindingKind::Sampled2D | TextureBindingKind::Storage2D => TextureDimension::D2,
            TextureBindingKind::Sampled3D => TextureDimension::D3,
        }
    }
    pub fn elements(&self) -> u32 {
        dataflow::texture_elements(self)
    }
}
#[derive(Clone, Debug)]
pub struct Inst {
    pub kind: InstKind,
    // Semantic requirement from this operation's operand and result facts, not source provenance.
    pub(crate) float_preserve: bool,
    #[cfg(feature = "compiler")]
    pub(crate) source_site: Option<std::sync::Arc<SourceSite>>,
    #[cfg(feature = "compiler")]
    pub(crate) generated_origin: Option<std::sync::Arc<GeneratedOrigin>>,
}
impl Inst {
    pub fn new(kind: InstKind) -> Self {
        Self { kind, float_preserve: true, #[cfg(feature = "compiler")] source_site: None, #[cfg(feature = "compiler")] generated_origin: None }
    }
    #[cfg(feature = "compiler")]
    pub fn source_site(&self) -> Option<&SourceSite> { self.source_site.as_deref() }
    #[cfg(feature = "compiler")]
    pub(crate) fn generated(kind: InstKind, origin: std::sync::Arc<GeneratedOrigin>) -> Self {
        Self { kind, float_preserve: true, source_site: None, generated_origin: Some(origin) }
    }
    #[cfg(feature = "compiler")]
    pub fn generated_origin(&self) -> Option<&GeneratedOrigin> { self.generated_origin.as_deref() }
}
#[derive(Clone, Debug)]
#[repr(u32)]
pub enum InstKind {
    /// 普通CPU调用借用原纹理绑定项或固定数组首项，不交接所有权。
    TextureBindingAddress { dst: Reg, texture: TextureSource },
    TextureSample {
        result: [Reg; 4],
        texture: TextureSource,
        coordinate: Vec<Reg>,
        lod: Reg,
    },
    TextureSize {
        result: Vec<Reg>,
        texture: TextureSource,
        level: Reg,
    },
    TextureLevels {
        dst: Reg,
        texture: TextureSource,
    },
    /// CPU采样降低阶段读取原资源描述符中的逐轴寻址位；不属于B可见指令。
    TextureAddress {
        dst: Reg,
        texture: TextureSource,
    },
    TextureFormat {
        dst: Reg,
        texture: TextureSource,
    },
    TextureRead {
        dst: Reg,
        texture: TextureSource,
        coordinate: Vec<Reg>,
        level: Reg,
        width: TextureReadWidth,
    },
    TextureFetch {
        result: [Reg; 4],
        texture: TextureSource,
        coordinate: Vec<Reg>,
        level: Reg,
    },
    LoadIndexed {
        dst: Reg,
        source: IndexedSource,
        offset: Reg,
        word: u32,
    },
    StoreIndexed {
        source: IndexedSource,
        offset: Reg,
        word: u32,
        value: Reg,
    },
    Atomic(Atomic),
    Append(Append),
    TileBarrier,
    TilePublish(Publication),
    TileCollective(TileCollective),
    TileLength(Reg),
    TileLane(Reg),
    TileLoad {
        dst: Reg,
        tile: usize,
        index: Reg,
        word: u32,
    },
    Subgroup {
        dst: Reg,
        op: SubgroupOp,
        value: Option<Reg>,
        argument: Option<Reg>,
    },
    Print {
        dst: Reg,
        value: Reg,
    },
    Call(Call),
    ViewLoad {
        dst: Reg,
        address: [Reg; 2],
        index: Reg,
        stride: ElementStride,
        word: u32,
    },
    RayQuery {
        scene: usize,
        origin: [Reg; 3],
        direction: [Reg; 3],
        minimum: Reg,
        maximum: Reg,
        cull_back_faces: Option<Reg>,
        result: RayResult,
    },
    Constant(Reg, Scalar, Bits) = 23,
    FunctionAddress(Reg, CallTarget),
    PositionAddress { dst: Reg, address: CallReference },
    /// Actual CPU BufferAddress stride; metadata only, never a payload read.
    BufferStride(Reg, usize),
    Index(Reg),
    Uniform(Reg, u32),
    LoadLocal(Reg, usize) = 29,
    StoreLocal(usize, Reg) = 30,
    LoadLocalIndexed {
        dst: Reg,
        base: usize,
        len: usize,
        index: Reg,
        word: u32,
    },
    StoreLocalIndexed {
        base: usize,
        len: usize,
        index: Reg,
        word: u32,
        value: Reg,
    },
    Load {
        dst: Reg,
        binding: usize,
        index: Reg,
        word: u32,
    },
    Store {
        binding: usize,
        index: Reg,
        word: u32,
        value: Reg,
    },
    Unary {
        dst: Reg,
        op: UnaryOp,
        a: Reg,
    },
    Binary {
        dst: Reg,
        op: BinaryOp,
        a: Reg,
        b: Reg,
    } = 36,
    IntegerDivide {
        result: IntegerDivisionResult,
        src: Reg,
        divisor: IntegerDivisor,
    },
    Cast {
        dst: Reg,
        src: Reg,
    },
    Math {
        dst: Reg,
        op: MathOp,
        args: Vec<Reg>,
    },
    Select {
        dst: Reg,
        condition: Reg,
        a: Reg,
        b: Reg,
    } = 40,
    If {
        condition: Reg,
        yes: Vec<Inst>,
        no: Vec<Inst>,
    } = 41,
    Loop {
        condition: Vec<Inst>,
        test: Reg,
        body: Vec<Inst>,
    } = 42,
    Break,
    Continue,
    // 当前静态展开函数的退出域；Exit 只离开最近的 Scope，不结束 invocation。
    Scope(Vec<Inst>),
    Exit,
    /// 将唯一拥有错误交回本普通函数的真实调用者，不退出最近的Scope。
    Raise(Reg) = 47,
    #[cfg(feature = "compiler")]
    Cleanup { slot:usize, body:Vec<Inst>, failure:Option<Box<crate::check::FailureScope>> },
    TextureStore {
        texture: TextureSource,
        coordinate: [Reg; 2],
        value: [Reg; 4],
    },
}
#[derive(Clone, Debug)]
pub enum RayResult {
    Any(Reg),
    Closest([Reg; 39]), // 基础命中、物体空间顶点、object_to_world、world_to_object。
}
impl RayResult {
    pub fn registers(&self) -> &[Reg] {
        match self {
            Self::Any(r) => std::slice::from_ref(r),
            Self::Closest(r) => r,
        }
    }
    pub fn map(&mut self, f: &impl Fn(Reg) -> Reg) {
        match self {
            Self::Any(r) => *r = f(*r),
            Self::Closest(r) => r.iter_mut().for_each(|r| *r = f(*r)),
        }
    }
}
#[derive(Clone, Debug)]
pub struct ValueCode {
    #[cfg(feature = "compiler")]
    pub(crate) entry_origin: Option<std::sync::Arc<ValueCodeEntry>>,
    #[cfg(feature = "compiler")]
    pub(crate) generated_origin: Option<std::sync::Arc<GeneratedOrigin>>,
    pub registers: Vec<Scalar>,
    pub locals: BTreeMap<usize, Ty>,
    pub code: Vec<Inst>,
    pub inputs: Vec<Reg>,
    pub outputs: Vec<Reg>,
}
#[derive(Clone, Debug)]
#[repr(C)]
pub struct CustomReduction {
    pub fields: Reduction,
    pub source_ty: Ty,
    pub ty: Ty,
    pub project: Option<ValueCode>,
    pub identity: ValueCode,
    pub combine: ValueCode,
}
#[derive(Clone, Debug)]
#[repr(C)]
pub struct CustomScan<R = CustomReduction> {
    pub values: R,
    pub head_word: Option<u32>,
}
#[derive(Clone, Debug)]
#[repr(C)]
pub struct CustomSegmentedReduction<R = CustomReduction> {
    pub values: R,
    pub head_word: u32,
    pub count: PrefixCount,
}
unsafe extern "C" {
    #[link_name = "codec.resource_plan::collective_summary_words"]
    fn summary_words(value_bytes: u32, extra: u32) -> usize;
    #[link_name = "codec.resource_plan::custom_scan_root"]
    fn custom_scan_root(count: u32, known: u32) -> u32;
}
fn collective_summary_words(value_bytes: u32, extra: u32) -> usize {
    unsafe { summary_words(value_bytes, extra) }
}
pub trait ReductionShape {
    fn value_type(&self) -> &Ty;
    fn fields(&self) -> &Reduction;
}
impl ReductionShape for CustomReduction {
    fn value_type(&self) -> &Ty {
        &self.ty
    }
    fn fields(&self) -> &Reduction {
        &self.fields
    }
}
impl<R: ReductionShape> CustomSegmentedReduction<R> {
    pub fn summary_words(&self) -> usize {
        collective_summary_words(self.values.value_type().size, 2)
    }
}
impl<R: ReductionShape> CustomScan<R> {
    pub fn summary_words(&self) -> usize {
        collective_summary_words(self.values.value_type().size, u32::from(self.head_word.is_some()))
    }
    pub fn needs_root_add(&self, program: &dyn ProgramInterface) -> bool {
        let count = program.buffers()[self.values.fields().source].count;
        unsafe { custom_scan_root(count.unwrap_or_default(), u32::from(count.is_some())) != 0 }
    }
}
#[cfg(feature = "compiler")]
pub struct Kernel<S> {
    pub stage: S,
    pub invariant_end: usize,
    pub initialize_end: usize,
    pub project_end: usize,
    pub source: Vec<Reg>,
    pub projected: Vec<Reg>,
    pub initial: Vec<Reg>,
    pub left: Vec<Reg>,
    pub right: Vec<Reg>,
    pub result: Vec<Reg>,
}
#[cfg(feature = "compiler")]
pub type ReductionKernel = Kernel<Stage>;

#[cfg(feature = "compiler")]
pub(crate) type PreparedReductionKernel = Kernel<ReductionBody>;

#[cfg(feature = "compiler")]
#[derive(Default)]
pub(crate) struct ReductionBody {
    pub(crate) registers: Vec<Scalar>,
    pub(crate) locals: BTreeMap<usize, Ty>,
    pub(crate) code: Vec<Inst>,
}

#[cfg(feature = "compiler")]
#[derive(Default)]
pub(crate) struct ReductionParts {
    pub(crate) stage: ReductionBody,
    pub(crate) parts: [Vec<Inst>; 3], // identity, project, combine
    pub(crate) source: Vec<Reg>,
    pub(crate) projected: Vec<Reg>,
    pub(crate) initial: Vec<Reg>,
    pub(crate) left: Vec<Reg>,
    pub(crate) right: Vec<Reg>,
    pub(crate) result: Vec<Reg>,
}

#[cfg(feature = "compiler")]
unsafe extern "C" {
    #[link_name = "bootstrap.ir_reduction::reduction_prefix_definitions"]
    fn reduction_prefix_definitions(code: dataflow::Span, ir: dataflow::Host, definitions: *mut u8);
}

#[cfg(feature = "compiler")]
fn prefix_definitions(code: &[Inst], registers: usize) -> Vec<u8> {
    let mut definitions = vec![0; registers];
    unsafe {
        reduction_prefix_definitions(dataflow::Span::slice(code), dataflow::HOST, definitions.as_mut_ptr());
    }
    definitions
}

#[cfg(feature = "compiler")]
impl ReductionKernel {
    pub(crate) fn prefix_definitions(&self) -> Vec<u8> {
        prefix_definitions(&self.stage.code[..self.invariant_end], self.stage.registers.len())
    }
}

#[cfg(feature = "compiler")]
impl CustomReduction {
    /// The original CPU and SPIR-V consumers share this B preparation.
    pub fn kernel(&self, stage: &Stage, project: bool, identity: bool) -> ReductionKernel {
        let mut inputs = Vec::new();
        let PreparedReductionKernel {
            stage: body, invariant_end, initialize_end, project_end, source, projected,
            initial, left, right, result,
        } = crate::optimize::prepare_reduction(self, project, identity, &mut inputs);
        let generated_origin = if inputs.is_empty() {
            stage.generated_origin.clone()
        } else {
            Some(std::sync::Arc::new(GeneratedOrigin {
                reason: GenerationReason::LocalReadForward,
                trigger: Some(GenerationAnchor::ReductionInputForward {
                    retained: stage.generated_origin.clone(), inputs,
                }),
            }))
        };
        let stage = Stage {
            domain: stage.domain, prefix: stage.prefix, selection: stage.selection,
            operation: stage.operation.clone(), operation_source: stage.operation_source.clone(),
            generated_origin, boundary_before: stage.boundary_before,
            registers: body.registers, locals: body.locals, code: body.code,
            reads: stage.reads.clone(), writes: stage.writes.clone(), write_regions: stage.write_regions.clone(),
            prefix_guarantees: stage.prefix_guarantees.clone(), element_guarantees: stage.element_guarantees.clone(),
            cross_access: stage.cross_access.clone(), tiles: Vec::new(),
        };
        ReductionKernel { stage, invariant_end, initialize_end, project_end, source, projected, initial, left, right, result }
    }
}

#[derive(Clone, Debug)]
#[repr(C)]
pub struct Reduction {
    pub source: usize,
    pub source_word: u32,
    pub target: usize,
    pub target_word: u32,
}
#[derive(Clone, Debug)]
#[repr(C)]
pub struct ReductionSpec {
    pub fields: Reduction,
    pub ty: Ty,
    pub operator: CollectiveOperator,
}
#[derive(Clone, Debug)]
#[repr(C)]
pub struct SegmentedReduction {
    pub values: ReductionSpec,
    pub head_word: u32,
    pub count: PrefixCount,
}
impl SegmentedReduction {
    pub fn summary_words(&self) -> usize {
        collective_summary_words(self.values.ty.size, 2)
    }
}
#[derive(Clone, Debug)]
#[repr(C)]
pub struct Scan {
    pub values: Reduction,
    pub ty: Ty,
    pub operator: CollectiveOperator,
    /// 同一不可变源记录的 bool 段起点；None 表示普通连续扫描。
    pub head_word: Option<u32>,
}
impl Scan {
    pub fn summary_words(&self) -> usize {
        collective_summary_words(self.ty.size, u32::from(self.head_word.is_some()))
    }
    pub fn needs_root_add(&self, program: &dyn ProgramInterface) -> bool {
        self.head_word.is_some()
            || self.values.target_word != 0
            || program.buffers()[self.values.target].stride != self.ty.size.div_ceil(4) * 4
    }
}
#[derive(Clone, Debug)]
#[repr(C)]
pub struct Compaction {
    pub source: usize,
    pub flags: usize,
    pub flag_word: u32,
    pub target: usize,
    pub count: usize,
    pub count_word: u32,
}
impl Compaction {
    pub fn scan(&self) -> Reduction {
        Reduction {
            source: self.flags,
            source_word: self.flag_word,
            target: self.target,
            target_word: 0,
        }
    }
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u32)]
pub enum SortOrder {
    Ascending,
    Descending,
}
#[derive(Clone, Debug)]
#[repr(C)]
pub struct Sorting {
    pub source: usize,
    pub keys: Vec<(u32, Scalar, SortOrder)>,
    pub target: usize,
}
#[derive(Clone, Debug)]
#[repr(C, u32)]
pub enum Operation<R = CustomReduction> {
    Map = 0,
    Reduce(ReductionSpec) = 1,
    CustomReduce(R) = 2,
    CustomScan(CustomScan<R>) = 3,
    CustomSegmentedReduce(CustomSegmentedReduction<R>) = 4,
    SegmentedReduce(SegmentedReduction) = 5,
    ScanExclusive(Scan) = 6,
    Compact(Compaction) = 7,
    StableSort(Sorting) = 8,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
#[repr(C)]
pub struct PrefixCount {
    pub binding: usize,
    pub word: u32,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub struct PrefixRelation {
    pub domain: usize,
    pub domain_region: Option<(u32,u32)>,
    pub count: PrefixCount,
}
impl PrefixRelation {
    pub fn domain_layout(&self,buffers:&[Buffer])->(u32,u32){self.domain_region.unwrap_or((0,buffers[self.domain].ty.size))}
    pub fn covers(&self,required:&Self,buffers:&[Buffer])->bool {
        let(a,bytes)=self.domain_layout(buffers);let(b,needed)=required.domain_layout(buffers);
        self.domain==required.domain&&self.count==required.count&&a<=b&&u64::from(b)+u64::from(needed)<=u64::from(a)+u64::from(bytes)
    }
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Selection {
    pub binding: usize,
    pub word: u32,
}
#[derive(Clone, Debug)]
pub struct Stage {
    pub domain: usize,
    pub prefix: Option<PrefixCount>,
    pub selection: Option<Selection>,
    pub operation: Operation,
    #[cfg(feature = "compiler")]
    pub(crate) operation_source: Option<std::sync::Arc<SourceSite>>,
    #[cfg(feature = "compiler")]
    pub(crate) generated_origin: Option<std::sync::Arc<GeneratedOrigin>>,
    pub boundary_before: bool,
    pub registers: Vec<Scalar>,
    // Key is the first logical component after this declaration; padding has no slot.
    pub locals: BTreeMap<usize, Ty>,
    pub code: Vec<Inst>,
    pub reads: Vec<usize>,
    pub writes: Vec<usize>,
    pub write_regions: BTreeMap<usize, BTreeSet<(u32, u32)>>,
    pub prefix_guarantees: Vec<PrefixRelation>,
    pub element_guarantees: Vec<ElementFact>,
    pub cross_access: Vec<usize>,
    pub tiles: Vec<Tile>,
}
#[derive(Clone, Debug)]
pub struct Tile {
    pub source: TileSource,
    pub ty: Ty,
    pub width: u32,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TileSource {
    Input { binding: usize, word: u32 },
    Published,
}
#[derive(Clone, Debug)]
#[repr(C)]
pub struct Publication {
    pub tile: usize,
    pub values: Vec<(u32, Reg)>,
}
/// 一次有界接纳包含预留与完整记录写入；不向源码泄露可散写票号。
#[derive(Clone, Debug)]
#[repr(C)]
pub struct Append {
    pub accepted: Reg,
    pub target: usize,
    pub count: PrefixCount,
    pub values: Vec<(u32, Reg)>,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum TileOp {
    ReduceSum,
    ScanExclusiveSum,
    ReduceMin,
    ReduceMax,
    ScanExclusiveMin,
    ScanExclusiveMax,
    ReduceBitAnd,
    ReduceBitOr,
    ReduceBitXor,
    ScanExclusiveBitAnd,
    ScanExclusiveBitOr,
    ScanExclusiveBitXor,
}
impl TileOp {
    pub fn operator(self) -> CollectiveOperator {
        match self {
            Self::ReduceSum | Self::ScanExclusiveSum => CollectiveOperator::Sum,
            Self::ReduceMin | Self::ScanExclusiveMin => CollectiveOperator::Min,
            Self::ReduceMax | Self::ScanExclusiveMax => CollectiveOperator::Max,
            Self::ReduceBitAnd | Self::ScanExclusiveBitAnd => CollectiveOperator::BitAnd,
            Self::ReduceBitOr | Self::ScanExclusiveBitOr => CollectiveOperator::BitOr,
            Self::ReduceBitXor | Self::ScanExclusiveBitXor => CollectiveOperator::BitXor,
        }
    }
    pub fn exclusive(self) -> bool {
        matches!(
            self,
            Self::ScanExclusiveSum
                | Self::ScanExclusiveMin
                | Self::ScanExclusiveMax
                | Self::ScanExclusiveBitAnd
                | Self::ScanExclusiveBitOr
                | Self::ScanExclusiveBitXor
        )
    }
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u32)]
pub enum CollectiveOperator {
    Sum,
    Min,
    Max,
    BitAnd,
    BitOr,
    BitXor,
}
impl CollectiveOperator {
    pub fn identity(self, scalar: Scalar) -> Bits {
        unsafe extern "C" {
            #[link_name = "codec.builtin_type::collective_identity"]
            fn identity(
                operator: CollectiveOperator, width: u32, signed: u32, floating: u32,
            ) -> Bits;
        }
        unsafe { identity(self, scalar.bit_width(), u32::from(scalar.is_signed()), u32::from(scalar.is_float())) }
    }
}
#[derive(Clone, Debug)]
#[repr(C)]
pub struct TileCollective {
    pub op: TileOp,
    pub tile: usize,
    pub results: Vec<(u32, Reg)>,
}
pub(crate) mod dataflow;
pub use tile::SharedWord;
#[cfg(feature = "compiler")]
pub(crate) use tile::{PrivateSlots, TilePhase, TilePhases};
#[cfg(feature = "compiler")]
#[cfg(feature = "compiler")]
pub(crate) use tile::{PlacedTiles, PrivateSlot, TileKey};
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
#[repr(u32)]
pub enum SubgroupOp {
    Lane,
    Size,
    Id,
    Elect,
    Any,
    All,
    Count,
    PrefixCount,
    BroadcastFirst,
    Shuffle,
    ShuffleXor,
    ShuffleUp,
    ShuffleDown,
    Sum,
    ExclusiveSum,
    Min,
    Max,
    BitAnd,
    BitOr,
    BitXor,
    ExclusiveBitAnd,
    ExclusiveBitOr,
    ExclusiveBitXor,
}
// Decode the paired private instruction discriminants into the original enum;
// its Rust representation and the public query result remain unchanged.
const SUBGROUP_OPERATIONS: [SubgroupOp; 23] = [
    SubgroupOp::Lane, SubgroupOp::Size, SubgroupOp::Id, SubgroupOp::Elect,
    SubgroupOp::Any, SubgroupOp::All, SubgroupOp::Count, SubgroupOp::PrefixCount,
    SubgroupOp::BroadcastFirst, SubgroupOp::Shuffle, SubgroupOp::ShuffleXor,
    SubgroupOp::ShuffleUp, SubgroupOp::ShuffleDown, SubgroupOp::Sum, SubgroupOp::ExclusiveSum,
    SubgroupOp::Min, SubgroupOp::Max, SubgroupOp::BitAnd, SubgroupOp::BitOr, SubgroupOp::BitXor,
    SubgroupOp::ExclusiveBitAnd, SubgroupOp::ExclusiveBitOr, SubgroupOp::ExclusiveBitXor,
];
#[derive(Clone, Copy, Default)]
#[repr(C)]
struct SubgroupFlags {
    basic: u32, vote: u32, arithmetic: u32, ballot: u32,
    shuffle: u32, shuffle_relative: u32, extended_types: u32,
}
impl From<SubgroupFlags> for SubgroupCapabilities {
    fn from(value: SubgroupFlags) -> Self {
        Self { basic: value.basic != 0, vote: value.vote != 0, arithmetic: value.arithmetic != 0,
            ballot: value.ballot != 0, shuffle: value.shuffle != 0,
            shuffle_relative: value.shuffle_relative != 0, extended_types: value.extended_types != 0 }
    }
}
#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct SubgroupCapabilities {
    pub basic: bool,
    pub vote: bool,
    pub arithmetic: bool,
    pub ballot: bool,
    pub shuffle: bool,
    pub shuffle_relative: bool,
    pub extended_types: bool,
}

const _: () = {
    use crate::codec::{ReadStatus, contracts::{self, Native, Slot}};

    unsafe extern "C" {
        #[link_name = "codec.value_wire::contract_write_subgroup_capabilities"]
        fn write(value: &SubgroupCapabilities, output: Slot, append: unsafe extern "C" fn(Slot, *const u8, usize));
        #[link_name = "codec.value_wire::contract_read_subgroup_capabilities"]
        fn read(input: contracts::Bytes, position: *mut usize, output: &mut SubgroupCapabilities) -> ReadStatus;
    }

    impl Native for SubgroupCapabilities {
        fn empty() -> Self { Self::default() }
        unsafe fn write(&self, output: Slot) {
            unsafe { write(self, output, contracts::append) }
        }
        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            let (bytes, position) = unsafe { contracts::input(context) };
            unsafe { read(bytes, position, output) }
        }
    }
    contracts::codec!(SubgroupCapabilities);
};

mod ray {
    use super::*;
    use std::alloc::{Layout, alloc, dealloc, handle_alloc_error, realloc};

    use super::dataflow::{Host, Span, HOST};

    #[repr(C)]
    struct Code { parts: [Span; 4] }

    #[repr(C)]
    struct Range { start: usize, end: usize }

    #[repr(C)]
    struct Memory {
        resize: unsafe extern "C" fn(*mut u8, usize, usize) -> *mut u8,
        release: unsafe extern "C" fn(*mut u8, usize),
    }

    unsafe extern "C" {
        #[link_name = "codec.type_layout::visit_ray_results"]
        fn visit_ray_results(code: Code, ranges: Span, source: Host, memory: Memory,
            range: unsafe extern "C" fn(Span, usize) -> Range, context: *mut c_void,
            visit: unsafe extern "C" fn(*mut c_void, usize, Reg) -> u32) -> u32;
    }

    unsafe extern "C" fn range(ranges: Span, index: usize) -> Range {
        let range = unsafe { ranges.as_slice::<std::ops::Range<usize>>().get_unchecked(index) };
        Range { start: range.start, end: range.end }
    }

    unsafe extern "C" fn resize(data: *mut u8, old: usize, bytes: usize) -> *mut u8 {
        let layout = Layout::from_size_align(bytes, align_of::<usize>()).unwrap_or_else(|_| std::process::abort());
        let next = if data.is_null() {
            unsafe { alloc(layout) }
        } else {
            let former = unsafe { Layout::from_size_align_unchecked(old, align_of::<usize>()) };
            unsafe { realloc(data, former, bytes) }
        };
        if next.is_null() { handle_alloc_error(layout); }
        next
    }

    unsafe extern "C" fn release(data: *mut u8, bytes: usize) {
        let layout = unsafe { Layout::from_size_align_unchecked(bytes, align_of::<usize>()) };
        unsafe { dealloc(data, layout); }
    }

    unsafe extern "C" fn forward<F: FnMut(usize, Reg) -> bool>(context: *mut c_void, group: usize, reg: Reg) -> u32 {
        u32::from(unsafe { &mut *context.cast::<F>() }(group, reg))
    }

    pub(super) fn result<F: FnMut(usize, Reg) -> bool>(
        stage: &Stage, ranges: &[std::ops::Range<usize>], visit: &mut F,
    ) -> bool {
        let spans = Code { parts: [Span::slice(&stage.code), Span::EMPTY, Span::EMPTY, Span::EMPTY] };
        let memory = Memory { resize, release };
        let status = unsafe { visit_ray_results(spans, Span::slice(ranges), HOST, memory, range,
            std::ptr::from_mut(visit).cast(), forward::<F>) };
        match status {
            0 => false,
            1 => true,
            _ => panic!("ray query result range out of bounds"),
        }
    }
}

impl Stage {
    /// 对实际消费的命中字段发射设备读取；未消费的顶点和矩阵不生成读取。
    pub fn ray_result_queries(&self, range: std::ops::Range<usize>) -> BTreeSet<Reg> {
        let mut queries = BTreeSet::new();
        self.visit_ray_result_queries(&[range], &mut |_, query| { queries.insert(query); true });
        queries
    }
    fn visit_ray_result_queries(&self, ranges: &[std::ops::Range<usize>],
        visit: &mut impl FnMut(usize, Reg) -> bool) -> bool {
        ray::result(self, ranges, visit)
    }
    pub fn requires_maximal_reconvergence(&self) -> bool {
        dataflow::stage_subgroup_uses(self, true) != 0
    }
    pub fn requires_float_preserve(&self, scalar: Scalar) -> bool {
        dataflow::float_preserve(self, scalar)
    }
    pub fn has_tile_scope(&self) -> bool {
        self.has_tile_scope_for(&self.code)
    }

    fn has_tile_scope_for(&self, code: &[Inst]) -> bool {
        tile::inspect_tile_uses(code, !self.tiles.is_empty(), None)
    }
    pub fn storage_tiles(&self) -> std::collections::BTreeSet<usize> {
        let mut output = BTreeSet::new();
        tile::inspect_tile_uses(&self.code, !self.tiles.is_empty(), Some(&mut output));
        output
    }
    pub(crate) const DEFAULT_WORKGROUP_WIDTH: u32 = 64;

    pub(crate) fn tile_workgroup_width(&self) -> Option<u32> {
        self.tile_workgroup_width_for(&self.code)
    }

    pub(crate) fn tile_workgroup_width_for(&self, code: &[Inst]) -> Option<u32> {
        self.has_tile_scope_for(code).then(|| self.tiles[0].width)
    }

    pub fn workgroup_width(&self) -> u32 {
        self.tile_workgroup_width().unwrap_or(Self::DEFAULT_WORKGROUP_WIDTH)
    }
    pub fn subgroup_operations(&self) -> BTreeSet<SubgroupOp> {
        let used = dataflow::stage_subgroup_uses(self, false);
        SUBGROUP_OPERATIONS.into_iter()
            .filter(|operation| (used & (1 << *operation as u32)) != 0)
            .collect()
    }
}
impl SubgroupCapabilities {
    pub fn from_operations(ops: impl IntoIterator<Item = SubgroupOp>) -> Self {
        let used = ops.into_iter().fold(0, |used, operation| used | (1 << operation as u32));
        subgroup_flags(used)
    }
}

fn subgroup_flags(used: u32) -> SubgroupCapabilities {
    unsafe { b_subgroup_flags(used).into() }
}

unsafe extern "C" {
    #[link_name = "codec.type_layout::subgroup_flags"]
    fn b_subgroup_flags(used: u32) -> SubgroupFlags;
}

#[derive(Clone, Debug)]
pub struct Program {
    pub(crate) name: String,
    #[cfg(feature = "compiler")]
    pub(crate) source_origin: Option<SourceOrigin>,
    #[cfg(feature = "compiler")]
    pub(crate) generated_origin: Option<std::sync::Arc<GeneratedOrigin>>,
    pub(crate) target: Target,
    pub(crate) buffers: Vec<Buffer>,
    pub(crate) accelerations: Vec<String>,
    pub(crate) textures: Vec<TextureBinding>,
    pub(crate) uniforms: Vec<Uniform>,
    pub(crate) uniform_bytes: u32,
    pub(crate) native_frame: Option<u32>,
    pub(crate) source_stages: usize,
    pub(crate) stages: Vec<Stage>,
    pub(crate) imports: BTreeMap<String, Vec<u8>>,
    #[cfg(feature = "compiler")]
    pub(crate) functions: std::sync::Arc<[FunctionBody]>,
    #[cfg(feature = "compiler")]
    pub(crate) resources: Option<Box<crate::application::Resources>>,
    pub(crate) prefix_requirements: Vec<PrefixRelation>,
    pub(crate) prefix_guarantees: Vec<PrefixRelation>,
    pub(crate) element_requirements: Vec<ElementFact>,
    pub(crate) element_guarantees: Vec<ElementFact>,
    pub(crate) length_requirements: Vec<(usize, usize)>,
}
#[repr(C)]
#[derive(Clone, Copy)]
pub(crate) struct ExecutionBuffers {
    pub(crate) indirect: usize,
    pub(crate) auxiliary: usize,
}
impl Program {
    pub(crate) fn write_regions(&self) -> BTreeMap<usize, BTreeSet<(u32, u32)>> {
        Self::stage_write_regions(&self.stages)
    }
    pub(crate) fn stage_write_regions(stages: &[Stage]) -> BTreeMap<usize, BTreeSet<(u32, u32)>> {
        let mut regions = BTreeMap::new();
        for stage in stages {
            for (&binding, written) in &stage.write_regions {
                regions.entry(binding).or_insert_with(BTreeSet::new).extend(written.iter().copied());
            }
        }
        regions
    }
    #[cfg(feature = "compiler")]
    pub fn source_origin(&self) -> Option<&SourceOrigin> { self.source_origin.as_ref() }
    pub fn textures(&self) -> &[TextureBinding] {
        &self.textures
    }
    pub fn texture_count(&self) -> usize {
        dataflow::texture_slots(&self.textures)
    }
    pub fn texture_offset(&self, binding: usize) -> usize {
        dataflow::texture_slots(&self.textures[..binding])
    }
    pub fn requires_ray_position_fetch(&self) -> bool {
        self.stages.iter().any(|stage|
            !stage.visit_ray_result_queries(&[6..15], &mut |_, _| false))
    }
    pub fn requires_texture_indexing(&self) -> bool {
        dataflow::texture_indexing(&self.textures)
    }
    pub fn requires_maximal_reconvergence(&self) -> bool {
        dataflow::program_subgroup_uses(&self.stages, true) != 0
    }
    pub fn subgroup_capabilities(&self) -> SubgroupCapabilities {
        subgroup_flags(dataflow::program_subgroup_uses(&self.stages, false))
    }

    /// 内部设备绑定：集合中间量与间接域参数各有一个必要槽，不占源码参数。
    pub fn indirect_buffer(&self) -> usize { self.execution_buffers().indirect }
    pub fn selection_buffer(&self) -> usize { self.indirect_buffer() + 1 }
    pub fn scan_source_buffer(&self) -> usize { self.indirect_buffer() + 2 }
    pub fn auxiliary_buffers(&self) -> usize { self.execution_buffers().auxiliary }
    pub(crate) fn execution_buffers(&self) -> ExecutionBuffers {
        dataflow::device_slots(&self.stages, self.buffers.len())
    }

    pub fn requires_sort(&self) -> bool {
        dataflow::program_sorting(&self.stages)
    }
    pub fn prefix_requirements(&self) -> &[PrefixRelation] {
        &self.prefix_requirements
    }
    pub fn prefix_guarantees(&self) -> &[PrefixRelation] {
        &self.prefix_guarantees
    }
    pub fn element_requirements(&self) -> &[ElementFact] { &self.element_requirements }
    pub fn element_guarantees(&self) -> &[ElementFact] { &self.element_guarantees }
    pub fn name(&self) -> &str {
        &self.name
    }
    pub fn target(&self) -> Target {
        self.target
    }
    pub fn buffers(&self) -> &[Buffer] {
        &self.buffers
    }
    pub fn accelerations(&self) -> &[String] {
        &self.accelerations
    }
    pub fn uniforms(&self) -> &[Uniform] {
        &self.uniforms
    }
    pub fn uniform_bytes(&self) -> u32 {
        self.uniform_bytes
    }
    pub fn stages(&self) -> &[Stage] {
        &self.stages
    }
    #[cfg(feature = "compiler")]
    pub fn describe(&self) -> String {
        program_description::describe(self)
    }
}
pub fn align_up(n: u32, a: u32) -> u32 {
    (n + a - 1) & !(a - 1)
}

#[doc(hidden)]
pub struct TaskPayloadElements<'a> {
    pub layout: &'a Ty,
    pub data: *const u8,
    pub stride: u32,
    pub count: u32,
    pub owned: bool,
}

#[doc(hidden)]
#[derive(Debug, PartialEq, Eq)]
pub enum TaskPayloadError { OwnedStorage, CpuStorage, CrossBorrow }

#[doc(hidden)]
#[repr(C)]
#[derive(Clone, Copy)]
pub struct TaskResultPosition {
    layout: *const Ty,
    data: *mut u8,
}

impl TaskResultPosition {
    /// # Safety
    /// The immutable Definitions that supplied the layout must still be alive.
    pub unsafe fn parts(&self) -> (&Ty, *mut u8) {
        (unsafe { &*self.layout }, self.data)
    }
}

#[doc(hidden)]
#[repr(C)]
#[derive(Default)]
pub struct TaskResultPositions {
    rows: *mut TaskResultPosition,
    count: usize,
    capacity: usize,
}

impl TaskResultPositions {
    pub fn merge(&mut self, nested: &mut Self) {
        unsafe { properties::merge_task_result_positions(self,nested); }
    }

    /// # Safety
    /// The original Definitions and recorded storage live through cleanup.
    pub unsafe fn consume(&self, consumed: impl FnMut(&Ty,*mut u8)) {
        unsafe { properties::consume_task_result_positions(self,consumed); }
    }
}

impl Drop for TaskResultPositions {
    fn drop(&mut self) { unsafe { properties::release_task_result_positions(self); } }
}

#[doc(hidden)]
#[repr(u32)]
pub enum TaskResultAction { Gather, Borrowed, Consume }

#[doc(hidden)]
pub trait TaskResultAccess {
    type Error;
    fn visit(&mut self, position: TaskResultPosition, action: TaskResultAction) -> Result<(), Self::Error>;
    fn check_cpu(&mut self, slot: usize) -> Result<(), Self::Error>;
    fn writable_base(&mut self, slot: usize) -> *mut u8;
}

#[doc(hidden)]
pub struct TaskPacket<'a> {
    pub types: &'a [Ty],
    pub input_type: usize,
    pub input: &'a [u8],
}

#[doc(hidden)]
pub trait TaskInputAccess {
    type Error;
    fn gather(&mut self, position: TaskResultPosition, shared: bool) -> Result<(), Self::Error>;
    fn lend(&mut self, slot: usize, writable: bool) -> Result<(), Self::Error>;
    fn row_base(&mut self, slot: usize, writable: bool) -> *const u8;
    fn install(&mut self) -> Result<(), Self::Error>;
}

impl TaskPacket<'_> {
    /// # Safety
    /// The input matches the generated task layout. The caller owns this
    /// storage and each resource lent by the binding through its handoff.
    pub unsafe fn bind<A: TaskInputAccess>(
        types: &[Ty], input_type: usize, input: &mut [u8], access: &mut A,
    ) -> Result<(), A::Error> {
        unsafe { properties::bind_task_inputs(types, input_type, input, access) }
    }

    /// # Safety
    /// This packet belongs to the work whose input references are being
    /// retired. Its original Definitions must stay alive during retirement.
    pub unsafe fn retire(self, consumed: impl FnMut(&Ty, *mut u8)) {
        unsafe { properties::retire_task_inputs(self, consumed) }
    }

    /// # Safety
    /// Input, output and nested positions must belong to the completed work
    /// Frame. The selected data and its layout must outlive the handoff.
    pub unsafe fn capture<A: TaskResultAccess>(
        self, output: &mut [u8], success: bool, nested: Option<&TaskResultPositions>, access: &mut A,
    ) -> Result<(), A::Error> {
        unsafe { properties::capture_task_results(self, output, success, nested, access) }
    }

    /// # Safety
    /// The generated packet and output must belong to the worker. The
    /// originating Definitions and recorded storage must live through cleanup.
    pub unsafe fn record(self, output: &[u8], positions: &mut TaskResultPositions) {
        unsafe { properties::record_task_results(self, output, positions) }
    }
}

#[doc(hidden)]
#[repr(C)]
pub struct TaskBuffers {
    allocation: *mut u8,
    input: *mut u8,
    input_bytes: usize,
    output: *mut u8,
    output_bytes: usize,
    nested: u32,
}

impl TaskBuffers {
    pub fn input_address(&self) -> *const u8 { self.input }

    pub fn output_address(&mut self) -> *mut u8 { self.output }

    pub fn input(&self) -> &[u8] {
        unsafe { std::slice::from_raw_parts(self.input,self.input_bytes) }
    }

    pub fn input_mut(&mut self) -> &mut [u8] {
        unsafe { std::slice::from_raw_parts_mut(self.input,self.input_bytes) }
    }

    pub fn output(&self) -> &[u8] {
        unsafe { std::slice::from_raw_parts(self.output,self.output_bytes) }
    }

    pub fn execution(&mut self) -> (&[u8],&mut [u8]) {
        // The native owner reserves separate input and output byte spans.
        unsafe {
            (std::slice::from_raw_parts(self.input,self.input_bytes),
             std::slice::from_raw_parts_mut(self.output,self.output_bytes))
        }
    }

    pub fn has_nested_completions(&self) -> bool { self.nested != 0 }

    pub fn clear_output(&mut self) {
        unsafe { properties::clear_task_storage(self.output,self.output_bytes); }
    }
}

impl Drop for TaskBuffers {
    fn drop(&mut self) { unsafe { properties::release_task_buffers(self.allocation); } }
}

impl Ty {
    #[doc(hidden)]
    pub fn matches_task_completion(&self, output: *const u8, completion: *const u8) -> bool {
        properties::matches_task_completion(self, output, completion)
    }

    /// # Safety
    /// The declared input fields are initialized at source. The output type
    /// is the generated completion layout for this packet.
    #[doc(hidden)]
    pub unsafe fn task_buffers(&self, output: &Ty, source: *const u8) -> TaskBuffers {
        unsafe { properties::create_task_buffers(self,output,source) }
    }

    /// # Safety
    /// Each source and destination record covers this type's fields and the
    /// source fields are initialized. Each record starts at the given stride.
    #[doc(hidden)]
    pub unsafe fn copy_initialized_fields(
        &self, records: usize, stride: usize, source: *const u8, target: *mut u8,
    ) {
        unsafe { properties::copy_initialized_fields(self,records,stride,source,target); }
    }

    /// # Safety
    /// Source fields are initialized and target has a Value slot per component.
    #[doc(hidden)]
    pub unsafe fn decode_packed_uniform(&self, source: *const c_void, target: *mut crate::resource::Value) {
        unsafe { properties::decode_packed_uniform(self,source,target); }
    }

    /// # Safety
    /// The output covers this generated task start result layout.
    #[doc(hidden)]
    pub unsafe fn clear_task_start(&self, output: *mut u8) {
        unsafe { properties::clear_task_storage(output,self.size as usize) }
    }

    /// # Safety
    /// The output is the cleared start result for this task. The payload is its
    /// owned task handle on success, or the original system error code.
    #[doc(hidden)]
    pub unsafe fn publish_task_start(&self, output: *mut u8, success: bool, payload: u64) {
        unsafe { properties::publish_task_start(self, output, success, payload) }
    }

    /// # Safety
    /// The output is the original caller-owned completion with valid extent and
    /// payload offsets. The result bytes do not overlap that completion.
    #[doc(hidden)]
    pub unsafe fn publish_task_completion(output: *mut u8, result: &[u8], error: *const c_void) {
        unsafe { properties::publish_task_completion(output, result, error) }
    }

    /// Select the active dataset handles of a task value and its CPU elements.
    ///
    /// # Safety
    /// The original layout, initialized bytes and all returned elements must
    /// stay readable during the call. The native selection is exclusive to
    /// this call and stays alive through the subsequent transfer.
    #[doc(hidden)]
    pub unsafe fn select_task_payload<'a>(
        &self,
        data: *const u8,
        selection: *mut c_void,
        shared: bool,
        consumed: impl Fn(*const u8, u32) -> bool,
        dataset: impl FnMut(usize) -> Option<TaskPayloadElements<'a>>,
    ) -> Result<(), TaskPayloadError> {
        unsafe { properties::select_task_payload(self, data, selection, shared, consumed, dataset) }
    }

    pub(crate) fn indexed_count(&self) -> Option<u32> {
        if self.array.is_some() {
            Some(self.values[0])
        } else if self.is_numeric() && self.components.len() > 1 {
            Some(self.components.len() as u32)
        } else {
            None
        }
    }

    pub(crate) fn indexed_element(&self) -> Option<(Self, u32)> {
        let count = self.indexed_count()?;
        let element = self.array.as_deref().cloned()
            .unwrap_or_else(|| Self::scalar(self.components[0].0));
        Some((element, count))
    }
}

impl CFunctionType {

    pub(crate) fn into_syntax(self) -> crate::ast::TypeName { crate::codec::types::function_syntax(self) }

    #[cfg(feature = "compiler")]
    pub(crate) fn into_ty(self) -> Ty {
        let name=crate::codec::types::function_name(&self);
        let mut ty=Ty::scalar(Scalar::U64);
        ty.name=name;
        ty.function=Some(Box::new(self));
        ty
    }
}

mod query;

// Shared bootstrap.scalar_fold::BinaryOperation ABI used by folding and SPIR-V.
#[cfg(feature = "compiler")]
#[repr(u32)]
pub(crate) enum ScalarBinaryOp {
    Add,
    Subtract,
    Multiply,
    Divide,
    And,
    Or,
    Xor,
    ShiftLeft,
    ShiftRight,
    ShiftRightSigned,
    Equal,
    NotEqual,
    Less,
    Greater,
    LessEqual,
    GreaterEqual,
}

#[cfg(feature = "compiler")]
impl From<BinaryOp> for ScalarBinaryOp {
    fn from(op: BinaryOp) -> Self {
        match op {
            BinaryOp::IAdd | BinaryOp::FAdd => Self::Add,
            BinaryOp::ISub | BinaryOp::FSub => Self::Subtract,
            BinaryOp::IMul | BinaryOp::FMul => Self::Multiply,
            BinaryOp::FDiv => Self::Divide,
            BinaryOp::And => Self::And,
            BinaryOp::Or => Self::Or,
            BinaryOp::Xor => Self::Xor,
            BinaryOp::ShiftLeft => Self::ShiftLeft,
            BinaryOp::ShiftRightLogical => Self::ShiftRight,
            BinaryOp::ShiftRightArithmetic => Self::ShiftRightSigned,
            BinaryOp::Compare(comparison) => match comparison {
                Comparison::Equal => Self::Equal,
                Comparison::NotEqual => Self::NotEqual,
                Comparison::Less => Self::Less,
                Comparison::Greater => Self::Greater,
                Comparison::LessEqual => Self::LessEqual,
                Comparison::GreaterEqual => Self::GreaterEqual,
            },
        }
    }
}

#[cfg(feature = "compiler")]
pub(crate) mod rewrite {
    use super::*;
    use std::{collections::btree_map, ffi::c_void, mem::{size_of, MaybeUninit}, ptr};

    #[derive(Clone, Copy)]
    #[repr(u32)]
    enum Kind {
        Instruction, Call, Target, Argument, DatasetBorrow, Reference, Storage,
        Indexed, Stride, Texture, AtomicOp, Alias, Effect, Division, Divisor,
        Ray = 16,
    }
    #[derive(Clone, Copy)]
    #[repr(C)]
    struct Node { data: *mut c_void, kind: Kind }
    impl Node {
        fn of<T>(value: &mut T, kind: Kind) -> Self { Self { data: ptr::from_mut(value).cast(), kind } }
        const EMPTY: Self = Self { data: ptr::null_mut(), kind: Kind::Instruction };
    }
    #[derive(Clone, Copy)]
    #[repr(C)]
    pub(crate) struct Span { data: *mut c_void, count: usize, stride: usize }
    impl Span {
        const EMPTY: Self = Self { data: ptr::null_mut(), count: 0, stride: 0 };
        pub(crate) fn slice<T>(values: &mut [T]) -> Self {
            let count=values.len();
            Self { data: values.as_mut_ptr().cast(), count, stride: size_of::<T>() }
        }
        fn pairs(values: &mut [(u32, Reg)]) -> Self {
            let count=values.len();
            Self { data: if count==0 { ptr::null_mut() } else {
                    // Keep the full slice's provenance while selecting the pair field.
                    unsafe { ptr::addr_of_mut!((*values.as_mut_ptr()).1).cast() }
                },
                count, stride: size_of::<(u32, Reg)>() }
        }
        fn publication_pairs(values: &mut [(u32, Reg)]) -> (Self, Self) {
            let count = values.len();
            if count == 0 { return (Self::EMPTY, Self::EMPTY); }
            let base = values.as_mut_ptr();
            let stride = size_of::<(u32, Reg)>();
            // Both fields keep the provenance of the same exclusive slice.
            let (word, register) = unsafe { (ptr::addr_of_mut!((*base).0), ptr::addr_of_mut!((*base).1)) };
            (Self { data: register.cast(), count, stride }, Self { data: word.cast(), count, stride })
        }
    }
    #[derive(Clone, Copy)]
    #[repr(C)]
    struct View {
        tag: u32, a: *mut usize, b: *mut usize, c: *mut usize, d: *mut usize,
        first: Span, second: Span, third: Span, left: Node, right: Node, len: usize,
    }
    impl View {
        fn tag(tag: u32) -> Self {
            Self { tag, a: ptr::null_mut(), b: ptr::null_mut(), c: ptr::null_mut(), d: ptr::null_mut(),
                first: Span::EMPTY, second: Span::EMPTY, third: Span::EMPTY,
                left: Node::EMPTY, right: Node::EMPTY, len: 0 }
        }
    }
    #[derive(Clone, Copy)]
    #[repr(C)]
    pub(crate) struct Host { inspect: unsafe extern "C" fn(Node) -> View }
    pub(crate) const HOST: Host = Host { inspect };
    fn optional(value: &mut Option<usize>) -> *mut usize {
        value.as_mut().map_or(ptr::null_mut(), ptr::from_mut)
    }

    // Nodes originate in exclusive original owners, never in the read-only query
    // views. Each projection splits disjoint concrete fields once. The B caller
    // finishes using those fields before projecting the same node again; it never
    // resizes/replaces containers, retains a view, or reborrows an enclosing owner
    // while a projected child is in use. Only genuine structured blocks recurse.
    unsafe extern "C" fn inspect(node: Node) -> View {
        match node.kind {
            Kind::Instruction => instruction(unsafe { &mut *node.data.cast::<Inst>() }),
            Kind::Call => {
                let call = unsafe { &mut *node.data.cast::<Call>() };
                let mut v = View::tag(0);
                v.first = Span::slice(&mut call.arguments); v.second = Span::slice(&mut call.memory);
                v.third = Span::slice(&mut call.values); v.a = optional(&mut call.error);
                v.left = Node::of(&mut call.target, Kind::Target); v
            }
            Kind::Target => match unsafe { &mut *node.data.cast::<CallTarget>() } {
                CallTarget::External(_) => View::tag(0), CallTarget::Defined(_) => View::tag(1),
                CallTarget::Indirect(reg) => { let mut v=View::tag(2); v.a=reg; v }
            },
            Kind::Argument => match unsafe { &mut *node.data.cast::<CallArgument>() } {
                CallArgument::Value { values, dataset_borrow, .. } => {
                    let mut v=View::tag(0); v.first=Span::slice(values);
                    v.left=dataset_borrow.as_deref_mut().map_or(Node::EMPTY, |b| Node::of(b, Kind::DatasetBorrow)); v
                }
                CallArgument::Reference { address, .. } => { let mut v=View::tag(1); v.left=Node::of(address, Kind::Reference); v }
            },
            Kind::DatasetBorrow => {
                let b=unsafe { &mut *node.data.cast::<DatasetBorrow>() }; let mut v=View::tag(0);
                v.first=Span::slice(&mut b.frame); v.a=&mut b.handle; v
            }
            Kind::Reference => {
                let r=unsafe { &mut *node.data.cast::<CallReference>() }; let mut v=View::tag(0);
                v.a=optional(&mut r.offset); v.left=Node::of(&mut r.storage, Kind::Storage); v
            }
            Kind::Storage => match unsafe { &mut *node.data.cast::<CallStorage>() } {
                CallStorage::Local { base, len } => { let mut v=View::tag(0); v.a=base; v.len=*len; v }
                CallStorage::Indexed(source) => { let mut v=View::tag(1); v.left=Node::of(source, Kind::Indexed); v }
            },
            Kind::Indexed => match unsafe { &mut *node.data.cast::<IndexedSource>() } {
                IndexedSource::Data { index, .. } => { let mut v=View::tag(0); v.a=index; v }
                IndexedSource::View { address, index, stride } => {
                    let mut v=View::tag(1); v.first=Span::slice(address); v.a=index; v.left=Node::of(stride, Kind::Stride); v
                }
                IndexedSource::Pointer { address, index, aliases, .. } => {
                    let mut v=View::tag(2); v.first=Span::slice(address); v.a=index; v.second=Span::slice(aliases); v
                }
                IndexedSource::Tile { index, .. } => { let mut v=View::tag(3); v.a=index; v }
            },
            Kind::Stride => match unsafe { &mut *node.data.cast::<ElementStride>() } {
                ElementStride::Constant(_) => View::tag(0),
                ElementStride::Value(words) => { let mut v=View::tag(1); v.first=Span::slice(words); v }
            },
            Kind::Texture => {
                let t=unsafe { &mut *node.data.cast::<TextureSource>() }; let mut v=View::tag(0);
                v.a=optional(&mut t.element); v.b=optional(&mut t.parameter); v
            }
            Kind::AtomicOp => {
                let mut v=View::tag(0);
                match unsafe { &mut *node.data.cast::<AtomicOp>() } {
                    AtomicOp::Load => {}
                    AtomicOp::Store(a)|AtomicOp::Add(a)|AtomicOp::Sub(a)|AtomicOp::Exchange(a)
                    |AtomicOp::Min(a)|AtomicOp::Max(a)|AtomicOp::And(a)|AtomicOp::Or(a)|AtomicOp::Xor(a) => { v.tag=1; v.a=a; }
                    AtomicOp::CompareExchange { expected, desired, .. } => { v.tag=2; v.a=expected; v.b=desired; }
                } v
            }
            Kind::Alias => match unsafe { &mut *node.data.cast::<MemoryAlias>() } {
                MemoryAlias::Local { base, len } => { let mut v=View::tag(0); v.a=base; v.len=*len; v }
                MemoryAlias::Data(_) => View::tag(1),
            },
            Kind::Effect => {
                let e=unsafe { &mut *node.data.cast::<MemoryAccess>() }; let mut v=View::tag(0);
                v.left=Node::of(&mut e.alias, Kind::Alias); v
            }
            Kind::Division => {
                let mut v=View::tag(0);
                match unsafe { &mut *node.data.cast::<IntegerDivisionResult>() } {
                    IntegerDivisionResult::Quotient(a)|IntegerDivisionResult::Remainder(a) => v.a=a,
                    IntegerDivisionResult::Both { quotient, remainder } => { v.a=quotient; v.b=remainder; }
                } v
            }
            Kind::Divisor => match unsafe { &mut *node.data.cast::<IntegerDivisor>() } {
                IntegerDivisor::Constant(_) => View::tag(0),
                IntegerDivisor::Value(a) => { let mut v=View::tag(1); v.a=a; v }
            },
            Kind::Ray => {
                let mut v=View::tag(0);
                v.first=Span::slice(match unsafe { &mut *node.data.cast::<RayResult>() } {
                    RayResult::Any(a) => std::slice::from_mut(a), RayResult::Closest(words) => words,
                }); v
            }
        }
    }

    fn instruction(value: &mut Inst) -> View {
        let kind = &mut value.kind;
        // InstKind's native discriminant is the original instruction tag.
        let mut v = View::tag(unsafe { ptr::from_mut(kind).cast::<u32>().read() });
        match kind {
            InstKind::TextureBindingAddress { dst, texture } => { v.a=dst; v.left=Node::of(texture,Kind::Texture); }
            InstKind::TextureSample { result, texture, coordinate, lod } => {
                v.first=Span::slice(result); v.second=Span::slice(coordinate); v.a=lod; v.left=Node::of(texture,Kind::Texture);
            }
            InstKind::TextureSize { result, texture, level } => { v.first=Span::slice(result); v.a=level; v.left=Node::of(texture,Kind::Texture); }
            InstKind::TextureLevels { dst, texture } => { v.a=dst; v.left=Node::of(texture,Kind::Texture); }
            InstKind::TextureAddress { dst, texture } => { v.a=dst; v.left=Node::of(texture,Kind::Texture); }
            InstKind::TextureFormat { dst, texture } => { v.a=dst; v.left=Node::of(texture,Kind::Texture); }
            InstKind::TextureRead { dst, texture, coordinate, level, .. } => { v.a=dst; v.b=level; v.first=Span::slice(coordinate); v.left=Node::of(texture,Kind::Texture); }
            InstKind::TextureFetch { result, texture, coordinate, level } => { v.first=Span::slice(result); v.second=Span::slice(coordinate); v.a=level; v.left=Node::of(texture,Kind::Texture); }
            InstKind::TextureStore { texture, coordinate, value } => {
                v.left = Node::of(texture, Kind::Texture);
                v.first = Span::slice(coordinate);
                v.second = Span::slice(value);
            }
            InstKind::LoadIndexed { dst, source, offset, .. } => { v.a=dst; v.b=offset; v.left=Node::of(source,Kind::Indexed); }
            InstKind::StoreIndexed { source, offset, value, .. } => { v.a=offset; v.b=value; v.left=Node::of(source,Kind::Indexed); }
            InstKind::Atomic(a) => { v.a=optional(&mut a.result); v.b=optional(&mut a.offset); v.left=Node::of(&mut a.target,Kind::Indexed); v.right=Node::of(&mut a.op,Kind::AtomicOp); }
            InstKind::Append(a) => { v.a=&mut a.accepted; v.first=Span::pairs(&mut a.values); }
            InstKind::TilePublish(publication) => {
                v.a = ptr::from_mut(&mut publication.tile);
                (v.first, v.second) = Span::publication_pairs(&mut publication.values);
            }
            InstKind::TileCollective(c) => { v.first=Span::pairs(&mut c.results); }
            InstKind::Subgroup { dst, value, argument, .. } => { v.a=dst; v.first=Span::slice(value.as_mut_slice()); v.second=Span::slice(argument.as_mut_slice()); }
            InstKind::Call(call) => { v.left=Node::of(call,Kind::Call); }
            InstKind::ViewLoad { dst, address, index, stride, .. } => { v.a=dst; v.b=index; v.first=Span::slice(address); v.left=Node::of(stride,Kind::Stride); }
            InstKind::RayQuery { origin, direction, minimum, maximum, cull_back_faces, result, .. } => {
                v.first=Span::slice(origin); v.second=Span::slice(direction); v.a=minimum; v.b=maximum; v.c=optional(cull_back_faces); v.left=Node::of(result,Kind::Ray);
            }
            InstKind::FunctionAddress(dst, target) => { v.a=dst; v.left=Node::of(target,Kind::Target); }
            InstKind::PositionAddress { dst, address } => { v.a=dst; v.left=Node::of(address,Kind::Reference); }
            InstKind::IntegerDivide { result, src, divisor } => { v.a=src; v.left=Node::of(divisor,Kind::Divisor); v.right=Node::of(result,Kind::Division); }
            InstKind::Math { dst, args, .. } => { v.a=dst; v.first=Span::slice(args); }
            InstKind::If { condition, yes, no } => { v.a=condition; v.first=Span::slice(yes); v.second=Span::slice(no); }
            InstKind::Loop { condition, test, body } => { v.a=test; v.first=Span::slice(condition); v.second=Span::slice(body); }
            InstKind::Scope(body) => { v.first=Span::slice(body); }
            fixed @ (
                InstKind::TileLength(_) | InstKind::TileLane(_) | InstKind::TileLoad { .. } |
                InstKind::Print { .. } | InstKind::Constant(..) | InstKind::BufferStride(..) |
                InstKind::Index(_) | InstKind::Uniform(..) | InstKind::LoadLocal(..) |
                InstKind::StoreLocal(..) | InstKind::LoadLocalIndexed { .. } |
                InstKind::StoreLocalIndexed { .. } | InstKind::Load { .. } |
                InstKind::Store { .. } | InstKind::Unary { .. } | InstKind::Binary { .. } |
                InstKind::Cast { .. } | InstKind::Select { .. } | InstKind::Raise(_)
            ) => v.left = Node::of(fixed, Kind::Instruction),
            InstKind::TileBarrier | InstKind::Break | InstKind::Continue |
            InstKind::Exit | InstKind::Cleanup { .. } => {}
        }
        v
    }

    #[repr(C)]
    struct CompactInput {
        code: dataflow::Span,
        registers: dataflow::Span,
        inputs: dataflow::Span,
        outputs: dataflow::Span,
        local_count: usize,
    }

    #[repr(C)]
    struct CompactDeclaration { present: u32, end: usize, count: usize }

    #[repr(C)]
    struct CompactHost {
        ir: dataflow::Host,
        context: *mut CompactLocals,
        declaration: *mut Ty,
        next: unsafe extern "C" fn(*mut CompactLocals, *mut Ty) -> CompactDeclaration,
        whole: unsafe extern "C" fn(*mut CompactLocals, *mut Ty, usize),
        scalar: unsafe extern "C" fn(*mut CompactLocals, *const Ty, usize, usize),
        release: unsafe extern "C" fn(*mut Ty),
        rewrite: Host,
    }

    struct CompactLocals {
        original: btree_map::IntoIter<usize, Ty>,
        output: *mut BTreeMap<usize, Ty>,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.ir_rewrite::compact_slots"]
        fn write_compact_slots(input: CompactInput, host: CompactHost) -> usize;
    }

    unsafe extern "C" fn take_declaration(context: *mut CompactLocals, declaration: *mut Ty) -> CompactDeclaration {
        let locals = unsafe { &mut *context };
        match locals.original.next() {
            Some((end, ty)) => {
                let count = ty.components.len();
                unsafe { declaration.write(ty); }
                CompactDeclaration { present: 1, end, count }
            }
            None => CompactDeclaration { present: 0, end: 0, count: 0 },
        }
    }

    unsafe extern "C" fn keep_declaration(context: *mut CompactLocals, declaration: *mut Ty, end: usize) {
        unsafe { (&mut *(*context).output).insert(end, declaration.read()); }
    }

    unsafe extern "C" fn keep_component(context: *mut CompactLocals, declaration: *const Ty, index: usize, end: usize) {
        let scalar = unsafe { &*declaration }.components[index].0;
        unsafe { (&mut *(*context).output).insert(end, Ty::scalar(scalar)); }
    }

    unsafe extern "C" fn release_declaration(declaration: *mut Ty) {
        unsafe { ptr::drop_in_place(declaration); }
    }

    pub(crate) fn compact_slots(
        code: &mut [Inst], registers: &mut Vec<Scalar>, locals: &mut BTreeMap<usize, Ty>,
        inputs: &mut [Reg], outputs: &mut [Reg],
    ) {
        let mut declaration = MaybeUninit::uninit();
        let input = CompactInput {
            code: dataflow::Span::mutable(code), registers: dataflow::Span::mutable(registers),
            inputs: dataflow::Span::mutable(inputs), outputs: dataflow::Span::mutable(outputs),
            local_count: locals.last_key_value().map_or(0, |(&end, _)| end),
        };
        let mut context = CompactLocals { original: std::mem::take(locals).into_iter(), output: locals };
        let host = CompactHost {
            ir: dataflow::HOST, context: &mut context, declaration: declaration.as_mut_ptr(),
            next: take_declaration, whole: keep_declaration, scalar: keep_component,
            release: release_declaration, rewrite: HOST,
        };
        // The original Rust vector contains the initialized prefix written by B.
        let kept = unsafe { write_compact_slots(input, host) };
        unsafe { registers.set_len(kept); }
    }
}

mod tile {
    //! 发布点切分块内阶段；私有值与共享 word 分别按实际消费者安排生命周期。
    use super::*;
    use std::{ffi::c_void, mem::MaybeUninit};
    #[cfg(feature = "compiler")]
    use std::collections::{BTreeMap, BTreeSet};
    #[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
    pub enum SharedWord {
        Input { binding: usize, word: u32 },
        Published { tile: usize, word: u32 },
    }
    #[cfg(feature = "compiler")]
    #[derive(Clone, Copy)]
    #[repr(C)]
    pub(crate) struct TileKey { storage: u64, owner: usize, pub(super) byte: u32 }

    #[cfg(feature = "compiler")]
    #[derive(Clone, Copy, Default)]
    #[repr(C)]
    pub(crate) struct TileExtents {
        pub(crate) narrow: usize,
        pub(crate) wide: usize,
    }

    #[cfg(feature = "compiler")]
    #[derive(Default)]
    pub(crate) struct PlacedTiles {
        pub(crate) words: dataflow::TileLayout,
        pub(crate) extents: TileExtents,
    }

    #[cfg(feature = "compiler")]
    #[repr(C)]
    struct TileLayoutResult { extents: TileExtents, count: usize }

    #[cfg(feature = "compiler")]
    #[repr(C)]
    struct TileLayoutInput {
        tiles: dataflow::Span,
        groups: dataflow::Span,
        publication_phases: dataflow::Span,
        uses: *mut dataflow::TileUse,
        use_count: usize,
        wide: u32,
        publish: u32,
    }

    #[cfg(feature = "compiler")]
    #[repr(C)]
    struct TileLayoutHost {
        ir: dataflow::Host,
        context: *mut c_void,
        words: unsafe extern "C" fn(*mut c_void, usize) -> *mut dataflow::TilePlacedWord,
    }

    #[cfg(feature = "compiler")]
    unsafe extern "C" {
        #[link_name = "bootstrap.stage_fusion::place_tile"]
        fn place_tile(input: TileLayoutInput, host: TileLayoutHost) -> TileLayoutResult;
    }

    #[cfg(feature = "compiler")]
    unsafe extern "C" fn reserve_placed_words(context: *mut c_void, count: usize) -> *mut dataflow::TilePlacedWord {
        let words = unsafe { &mut *context.cast::<dataflow::TileLayout>() };
        words.reserve_exact(count);
        words.as_mut_ptr()
    }


    #[cfg(feature = "compiler")]
    #[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
    #[repr(u64)]
    pub(crate) enum PrivateSlot {
        Register(Reg),
        Local(usize),
    }
    #[cfg(feature = "compiler")]
    #[repr(C)]
    #[derive(Clone, Copy)]
    pub(crate) struct TilePhase {
        pub code: dataflow::Span,
        pub step: dataflow::Node,
        pub live_in: dataflow::Span,
        pub saved: dataflow::Span,
    }

    #[cfg(feature = "compiler")]
    pub(crate) struct TilePhases<'code> {
        pub(crate) rows: dataflow::Span,
        code: std::marker::PhantomData<&'code [Inst]>,
    }

    #[cfg(feature = "compiler")]
    impl<'code> TilePhases<'code> {
        pub(crate) fn empty() -> Self {
            Self { rows: dataflow::Span::EMPTY, code: std::marker::PhantomData }
        }

        pub(crate) fn from_code(code: &'code [Inst]) -> Self {
            let rows = unsafe { build_tile_phases(dataflow::Span::slice(code), dataflow::HOST) };
            Self { rows, code: std::marker::PhantomData }
        }

        pub(crate) fn len(&self) -> usize { self.rows.count }

        pub(crate) fn phase(&self, index: usize) -> TilePhase {
            (unsafe { self.rows.as_slice::<TilePhase>() })[index]
        }
    }

    #[cfg(feature = "compiler")]
    impl Drop for TilePhases<'_> {
        fn drop(&mut self) { unsafe { release_tile_phase_rows(self.rows) } }
    }

    #[cfg(feature = "compiler")]
    #[derive(Default)]
    #[repr(C)]
    pub(crate) struct PrivateSlots {
        records: *mut c_void,
        root: usize,
        count: usize,
        capacity: usize,
    }

    #[cfg(feature = "compiler")]
    unsafe extern "C" {
        #[link_name = "bootstrap.private_slots::private_slots_insert"]
        fn insert_private_slot(slots: &mut PrivateSlots, key: PrivateSlot);
        #[link_name = "bootstrap.private_slots::private_slots_clear"]
        fn clear_private_slots(slots: &mut PrivateSlots);
        #[link_name = "bootstrap.tile_liveness::build_tile_phases"]
        fn build_tile_phases(code: dataflow::Span, ir: dataflow::Host) -> dataflow::Span;
        #[link_name = "bootstrap.tile_liveness::release_tile_phase_rows"]
        fn release_tile_phase_rows(phases: dataflow::Span);
    }

    #[cfg(feature = "compiler")]
    impl PrivateSlots {
        pub(crate) fn insert(&mut self, slot: PrivateSlot) {
            unsafe { insert_private_slot(self, slot) }
        }

    }

    #[cfg(feature = "compiler")]
    impl FromIterator<PrivateSlot> for PrivateSlots {
        fn from_iter<T: IntoIterator<Item = PrivateSlot>>(source: T) -> Self {
            let mut slots = Self::default();
            for slot in source { slots.insert(slot); }
            slots
        }
    }

    #[cfg(feature = "compiler")]
    impl Drop for PrivateSlots {
        fn drop(&mut self) { unsafe { clear_private_slots(self) } }
    }

    #[cfg(feature = "compiler")]
    impl PrivateSlot {
        pub(crate) fn scalar<'a>(
            self, registers: &'a [Scalar], locals: &'a BTreeMap<usize, Ty>,
        ) -> &'a Scalar {
            match self {
                Self::Register(reg) => &registers[reg],
                Self::Local(slot) => {
                    let (end, ty) = locals.range(slot + 1..).next().unwrap();
                    &ty.components[slot + ty.components.len() - end].0
                }
            }
        }
    }

    #[repr(C)]
    struct StorageHost {
        tiles: dataflow::Span,
        registers: dataflow::Span,
        fields: dataflow::Host,
    }

    #[repr(C)]
    #[derive(Clone, Copy)]
    pub(super) struct TileGroup {
        storage: u64,
        owner: usize,
        first: u32,
        end: u32,
    }

    type StorageRead = unsafe extern "C" fn(*mut c_void, u64, usize, u32, i64);

    #[repr(C)]
    pub(crate) struct StorageLayout {
        publication_phases: *mut i64,
        group_storage: *mut c_void,
        reserve_groups: unsafe extern "C" fn(*mut c_void, usize) -> *mut c_void,
    }

    #[repr(C)]
    struct StorageOutput {
        context: *mut c_void,
        read: StorageRead,
        layout: StorageLayout,
    }

    #[cfg(feature = "compiler")]
    #[repr(C)]
    struct TileUsageInput {
        code: dataflow::Span,
        source: StorageHost,
        layout: StorageLayout,
        first_phase: i64,
    }

    #[cfg(feature = "compiler")]
    #[repr(C)]
    struct TileUsageOutput {
        context: *mut c_void,
        reserve: unsafe extern "C" fn(*mut c_void, usize) -> *mut dataflow::TileUse,
    }

    #[cfg(feature = "compiler")]
    #[repr(C)]
    struct TileUsageResult { storage: StorageFacts, count: usize }

    #[repr(C)]
    pub(super) struct StorageFacts { pub(super) preserve: u32, pub(super) group_count: usize }

    unsafe extern "C" {
        #[link_name = "codec.type_layout::storage_facts"]
        fn b_storage_facts(code: dataflow::Span, host: StorageHost, phase: i64, output: StorageOutput) -> StorageFacts;
        #[cfg(feature = "compiler")]
        #[link_name = "bootstrap.stage_fusion::collect_tile_usage"]
        fn b_collect_tile_usage(input: TileUsageInput, output: TileUsageOutput) -> TileUsageResult;
    }

    unsafe extern "C" fn reserve_tile_groups(storage: *mut c_void, count: usize) -> *mut c_void {
        let groups = unsafe { &mut *storage.cast::<Vec<MaybeUninit<TileGroup>>>() };
        groups.resize_with(count, MaybeUninit::uninit);
        groups.as_mut_ptr().cast()
    }

    fn storage_host(stage: &Stage) -> StorageHost {
        StorageHost {
            tiles: dataflow::Span::slice(&stage.tiles),
            registers: dataflow::Span::slice(&stage.registers),
            fields: dataflow::HOST,
        }
    }

    impl StorageLayout {
        pub(crate) const READS: Self = Self {
            publication_phases: std::ptr::null_mut(),
            group_storage: std::ptr::null_mut(),
            reserve_groups: reserve_tile_groups,
        };

        fn new(publication_phases: *mut i64, group_storage: *mut c_void) -> Self {
            Self { publication_phases, group_storage, reserve_groups: reserve_tile_groups }
        }
    }

    #[cfg(feature = "compiler")]
    unsafe extern "C" fn reserve_tile_reads(context: *mut c_void, count: usize) -> *mut dataflow::TileUse {
        let reads = unsafe { &mut *context.cast::<Vec<dataflow::TileUse>>() };
        reads.reserve_exact(count);
        reads.as_mut_ptr()
    }

    #[cfg(feature = "compiler")]
    pub(super) fn storage_usage(
        stage: &Stage, phases: &mut [i64], groups: &mut Vec<MaybeUninit<TileGroup>>,
    ) -> (Vec<dataflow::TileUse>, StorageFacts) {
        let layout = StorageLayout::new(phases.as_mut_ptr(), std::ptr::from_mut(groups).cast());
        let mut reads = Vec::new();
        let input = TileUsageInput {
            code: dataflow::Span::slice(&stage.code), source: storage_host(stage), layout, first_phase: 0,
        };
        let output = TileUsageOutput { context: std::ptr::from_mut(&mut reads).cast(), reserve: reserve_tile_reads };
        let result = unsafe { b_collect_tile_usage(input, output) };
        // The collector initializes exactly the prefix it returns.
        unsafe { reads.set_len(result.count); }
        (reads, result.storage)
    }

    impl Tile {
        pub(crate) fn shared_word(&self, tile: usize, word: u32) -> SharedWord {
            match self.source {
                TileSource::Input {
                    binding,
                    word: base,
                } => SharedWord::Input {
                    binding,
                    word: base + word,
                },
                TileSource::Published => SharedWord::Published { tile, word },
            }
        }
    }
    impl Stage {
        pub fn storage_words(&self) -> BTreeSet<SharedWord> {
            let mut words = BTreeSet::new();
            if !self.tiles.is_empty() {
                unsafe extern "C" fn read(context: *mut c_void, storage: u64, owner: usize, word: u32, _phase: i64) {
                    let words = unsafe { &mut *context.cast::<BTreeSet<SharedWord>>() };
                    words.insert(if storage == 0 {
                        SharedWord::Input { binding: owner, word }
                    } else {
                        SharedWord::Published { tile: owner, word }
                    });
                }
                let output = StorageOutput {
                    context: std::ptr::from_mut(&mut words).cast(), read,
                    layout: StorageLayout::READS,
                };
                unsafe { b_storage_facts(dataflow::Span::slice(&self.code), storage_host(self), -1, output); }
            }
            words
        }

        pub fn shared_word(&self, tile: usize, word: u32) -> SharedWord {
            self.tiles[tile].shared_word(tile, word)
        }
        #[cfg(feature = "compiler")]
        pub(crate) fn tile_phases(&self) -> TilePhases<'_> {
            TilePhases::from_code(&self.code)
        }
        // (实际单元类型，所属类型平面的槽，单元内字节)；CPU继续使用原u32字流。
        #[cfg(feature = "compiler")]
        pub(crate) fn tile_layout(
            &self, wide: bool,
        ) -> (PlacedTiles, dataflow::InputFragments, Vec<dataflow::TileUse>) {
            self.place_tile_layout(wide, true)
        }

        #[cfg(feature = "compiler")]
        fn place_tile_layout(
            &self, wide: bool, publish: bool,
        ) -> (PlacedTiles, dataflow::InputFragments, Vec<dataflow::TileUse>) {
            if self.tiles.is_empty() {
                return (PlacedTiles::default(), Vec::new(), Vec::new());
            }
            let dataflow::LayoutFacts { reads: mut uses, publication_phases, groups } = dataflow::tile_layout_facts(self);
            // Vulkan normalizes the layout input to cells after the exact reads are consumed.
            let inputs = if publish { dataflow::input_fragments(self, &uses) } else { Vec::new() };
            let mut words = Vec::new();
            let input = TileLayoutInput {
                tiles: dataflow::Span::slice(&self.tiles), groups: dataflow::Span::slice(&groups),
                publication_phases: dataflow::Span::slice(&publication_phases),
                uses: uses.as_mut_ptr(), use_count: uses.len(), wide: u32::from(wide), publish: u32::from(publish),
            };
            let result = unsafe {
                place_tile(input, TileLayoutHost {
                    ir: dataflow::HOST, context: std::ptr::from_mut(&mut words).cast(),
                    words: reserve_placed_words,
                })
            };
            // B initialized and compacted precisely this prefix of the output storage.
            unsafe { words.set_len(result.count); }
            (PlacedTiles { words, extents: result.extents }, inputs, uses)
        }


        #[cfg(feature = "compiler")]
        pub fn tile_data_bytes(&self) -> u64 {
            self.tile_data_bytes_for(self.workgroup_width())
        }
        #[cfg(feature = "compiler")]
        pub(super) fn tile_data_bytes_for(&self, width: u32) -> u64 {
            let words = self.place_tile_layout(false, false).0.extents.narrow;
            words as u64 * u64::from(width) * 4
        }
        pub fn tile_scratch_bytes(&self) -> u64 {
            // A stage with a contributing collective uses the original tile width.
            let width = self.tiles.first().map_or(Self::DEFAULT_WORKGROUP_WIDTH, |tile| tile.width);
            self.tile_scratch_bytes_for(width)
        }
        pub(super) fn tile_scratch_bytes_for(&self, width: u32) -> u64 {
            unsafe {
                tile_scratch_bytes(width, dataflow::Span::slice(&self.code),
                    dataflow::Span::slice(&self.registers), dataflow::HOST)
            }
        }
        #[cfg(feature = "compiler")]
        pub fn tile_bytes(&self) -> u64 {
            let width = self.workgroup_width();
            self.tile_data_bytes_for(width) + self.tile_scratch_bytes_for(width)
        }
    }

    pub(super) fn inspect_tile_uses(code: &[Inst], has_tiles: bool, output: Option<&mut BTreeSet<usize>>) -> bool {
        let output = output.map_or(std::ptr::null_mut(), |set| std::ptr::from_mut(set).cast());
        // Both the original code and the optional set are lent through this synchronous query.
        unsafe { b_tile_uses(dataflow::Span::slice(code), u32::from(has_tiles), dataflow::HOST, output, include_tile) != 0 }
    }

    unsafe extern "C" {
        #[link_name = "codec.type_layout::tile_uses"]
        fn b_tile_uses(code: dataflow::Span, has_tiles: u32, host: dataflow::Host, output: *mut c_void,
            include: unsafe extern "C" fn(*mut c_void, usize)) -> u32;
    }

    unsafe extern "C" fn include_tile(output: *mut c_void, tile: usize) {
        unsafe { &mut *output.cast::<BTreeSet<usize>>() }.insert(tile);
    }

    unsafe extern "C" {
        #[link_name = "codec.type_layout::tile_scratch_bytes"]
        fn tile_scratch_bytes(width: u32, code: dataflow::Span, registers: dataflow::Span,
            host: dataflow::Host) -> u64;
    }
}
