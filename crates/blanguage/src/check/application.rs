//! 应用入口是一次普通 CPU 值函数调用，不伪造 dataset 或 parallel 域。
use super::cooperative::Argument;
use super::*;
use crate::ir::dataflow;
use std::{ffi::c_void, ptr};
struct DatasetLoopCode<'a, 'w> {
    builder: &'a mut Builder<'w>,
    length: Reg,
    trigger: Option<GenerationAnchor>,
    condition_origin: Arc<GeneratedOrigin>,
    outer: Vec<Inst>,
    condition: Vec<Inst>,
}

fn dataset_drop_origin(reason: GenerationReason, trigger: &Option<GenerationAnchor>) -> Arc<GeneratedOrigin> {
    Arc::new(GeneratedOrigin { reason, trigger: trigger.clone() })
}

impl DatasetLoopCode<'_, '_> {
    const HOST: super::dataset_drop::LoopHost = super::dataset_drop::LoopHost {
        start: Self::start, load: Self::load, constant: Self::constant, binary: Self::binary,
        body: Self::body, advance: Self::advance, finish: Self::finish,
    };

    fn origin(&self, site: super::dataset_drop::LoopSite) -> Arc<GeneratedOrigin> {
        match site {
            super::dataset_drop::LoopSite::Condition => self.condition_origin.clone(),
            super::dataset_drop::LoopSite::Index => dataset_drop_origin(GenerationReason::DatasetDropIndex, &self.trigger),
        }
    }

    unsafe extern "C" fn start(context: *mut c_void) -> usize {
        let code = unsafe { &mut *context.cast::<Self>() };
        let slot = code.builder.local_slots(&Ty::scalar(Scalar::U32)).0[0];
        let origin = dataset_drop_origin(GenerationReason::DatasetDropCursor, &code.trigger);
        code.builder.code.push(Inst::generated(InstKind::StoreLocal(slot, code.length), origin));
        code.outer = std::mem::take(&mut code.builder.code);
        slot
    }

    unsafe extern "C" fn load(context: *mut c_void, slot: usize) -> Reg {
        let code = unsafe { &mut *context.cast::<Self>() };
        let reg = code.builder.reg(Scalar::U32);
        code.builder.code.push(Inst::generated(InstKind::LoadLocal(reg, slot), code.condition_origin.clone()));
        reg
    }

    unsafe extern "C" fn constant(context: *mut c_void, bits: u32, site: super::dataset_drop::LoopSite) -> Reg {
        let code = unsafe { &mut *context.cast::<Self>() };
        let origin = code.origin(site);
        code.builder.constant_with_origin(Scalar::U32, bits.into(), Some(origin)).regs[0]
    }

    unsafe extern "C" fn binary(context: *mut c_void, operator: super::dataset_drop::LoopBinary, a: Reg, b: Reg) -> Reg {
        use super::dataset_drop::{LoopBinary, LoopSite};
        let code = unsafe { &mut *context.cast::<Self>() };
        let (op, scalar, site) = match operator {
            LoopBinary::Positive => (ir::BinaryOp::Compare(ir::Comparison::Greater), Scalar::Bool, LoopSite::Condition),
            LoopBinary::Previous => (ir::BinaryOp::ISub, Scalar::U32, LoopSite::Index),
        };
        let dst = code.builder.reg(scalar);
        let origin = code.origin(site);
        code.builder.code.push(Inst::generated(InstKind::Binary { dst, op, a, b }, origin));
        dst
    }

    unsafe extern "C" fn body(context: *mut c_void) {
        let code = unsafe { &mut *context.cast::<Self>() };
        code.condition = std::mem::take(&mut code.builder.code);
    }

    unsafe extern "C" fn advance(context: *mut c_void, slot: usize, index: Reg) {
        let code = unsafe { &mut *context.cast::<Self>() };
        let origin = dataset_drop_origin(GenerationReason::DatasetDropAdvance, &code.trigger);
        code.builder.code.push(Inst::generated(InstKind::StoreLocal(slot, index), origin));
    }

    unsafe extern "C" fn finish(context: *mut c_void, test: Reg) {
        let code = unsafe { &mut *context.cast::<Self>() };
        let body = std::mem::replace(&mut code.builder.code, std::mem::take(&mut code.outer));
        let condition = std::mem::take(&mut code.condition);
        let origin = dataset_drop_origin(GenerationReason::DatasetDropLoop, &code.trigger);
        code.builder.code.push(Inst::generated(InstKind::Loop { condition, test, body }, origin));
    }
}

impl Builder<'_> {
    pub(in crate::check) async fn application_drop(&mut self, data: &Data, retained: &view::Borrow, span: Span) -> Result<()> {
        unsafe { self.world.call(self.application_drop_with(data, retained, span, Self::drop_application_elements)).await }
    }

    pub(in crate::check) async fn drop_task_owned_dataset(&mut self, data: &Data, retained: &view::Borrow, span: Span) -> Result<()> {
        unsafe { self.world.call(self.application_drop_with(data, retained, span, async |builder, data, _, span| {
            unsafe { builder.world.call(builder.drop_application_elements_with(data, span, async |builder, _, place| {
                unsafe { builder.world.call(builder.drop_task_completion_element(&place, span)).await }
            })).await }
        })).await }
    }

    async fn application_drop_with(&mut self, data: &Data, retained: &view::Borrow, span: Span,
        release_elements: impl std::ops::AsyncFnOnce(&mut Self, &DataReference, &view::Borrow, Span) -> Result<()>,
    ) -> Result<()> {
        use super::dataset_drop::{self as drop_plan, ParentRelease};
        self.check_view_requirement(view::Requirement::Unborrowed {
            resource: view::resource_borrow(data), borrow: retained.clone(), kind: view::Exclusion::Resource, span,
        })?;
        if self.application_position_borrowed(data.root.identity()) {
            return self.fail(span, "B227", "dataset 的元素仍被当前游标或位置借用，不能结束父存储");
        }
        let plan = unsafe { drop_plan::parent_release(
            u32::from(data.ty.owns_resources()), u32::from(data.length.maximum() != 0), u32::from(data.place.is_some()),
        ) };
        let handle = match plan {
            ParentRelease::Elements | ParentRelease::RefreshElements => {
                let data = if matches!(plan, ParentRelease::RefreshElements) {
                    let place = unsafe { data.place.as_ref().unwrap_unchecked() };
                    unsafe { self.world.call(self.read_cleanup_storage(place, async |builder| {
                        unsafe { builder.world.call(builder.refresh_application_data(data.clone(), span)).await }
                    })).await }?
                } else {
                    data.clone()
                };
                let data = DataReference::direct(data);
                release_elements(self, &data, retained, span).await?;
                data.data.root.regs[0]
            }
            ParentRelease::StoredHandle => {
                let place = unsafe { data.place.as_ref().unwrap_unchecked() }.clone().project(Ty::scalar(Scalar::U32), &[0]);
                let value = unsafe { self.world.call(self.read_cleanup_storage(&place, async |builder| {
                    unsafe { builder.world.call(builder.read_place(&place, span, None)).await }
                })).await }?;
                value.regs[0]
            }
            ParentRelease::Handle => data.root.regs[0],
        };
        let trigger = self.source_site.clone().map(GenerationAnchor::Syntax);
        let kind = self.application_release(handle).kind;
        self.code.push(Inst::generated(kind, dataset_drop_origin(GenerationReason::DatasetRelease, &trigger)));
        Ok(())
    }

    async fn drop_application_elements(&mut self, data: &DataReference, retained: &view::Borrow, span: Span) -> Result<()> {
        unsafe { self.world.call(self.drop_application_elements_with(data, span, async |builder, data, place| {
            unsafe { builder.world.call(builder.drop_dataset_element(data, place, retained, span)).await }
        })).await }
    }

    async fn drop_dataset_element(&mut self, data: &DataReference, place: Place, retained: &view::Borrow, span: Span) -> Result<()> {
        use super::dataset_drop::{self as drop_plan, ElementRelease, Model};
        let model = match &data.elements {
            ElementFacts::Known(_) => Model::Known,
            ElementFacts::Common(..) => Model::Common,
            ElementFacts::Selected(..) => Model::Selected,
            ElementFacts::Unknown => Model::Unknown,
            ElementFacts::Input(_) => Model::Input,
            ElementFacts::Cleanup(_) => Model::Cleanup,
        };
        match unsafe { drop_plan::element_release(model) } {
            ElementRelease::Native => {
                let trigger = self.source_site.clone().map(GenerationAnchor::Syntax);
                let origin = dataset_drop_origin(GenerationReason::DatasetDropElementRead, &trigger);
                let value = unsafe { self.world.call(self.read_cleanup_storage(&place, async |builder| {
                    unsafe { builder.world.call(builder.read_storage_value(&place, span, Some(origin))).await }
                })).await }?;
                let element = unsafe { self.world.call(self.materialize_element(data, Some(value), &place)).await }?;
                let origin = dataset_drop_origin(GenerationReason::DatasetElementDrop, &trigger);
                unsafe { self.world.call(self.native_element_drop(element, retained, span, origin)).await }
            }
            ElementRelease::Owned => {
                let mut element = unsafe { self.world.call(self.materialize_element(data, None, &place)).await }?;
                owned_borrows::set_storage(&mut element, place);
                unsafe { self.world.call(self.drop_owned_tree(element, retained, span)).await }
            }
        }
    }

    async fn drop_application_elements_with(&mut self, data: &DataReference, span: Span,
        release_element: impl std::ops::AsyncFnOnce(&mut Self, &DataReference, Place) -> Result<()>,
    ) -> Result<()> {
        use super::dataset_drop as drop_plan;
        self.application_cpu(&data.data, span)?;
        let trigger = self.source_site.clone().map(GenerationAnchor::Syntax);
        let condition_origin = dataset_drop_origin(GenerationReason::DatasetDropCondition, &trigger);
        let mut code = DatasetLoopCode {
            builder: self, length: data.length.regs[0], trigger, condition_origin,
            outer: Vec::new(), condition: Vec::new(),
        };
        let plan = unsafe { drop_plan::begin_drop_loop(ptr::from_mut(&mut code).cast(), DatasetLoopCode::HOST) };
        let maximum = unsafe { drop_plan::index_maximum(data.length.maximum()) };
        let index = Value {
            ty: Ty::scalar(Scalar::U32), regs: vec![plan.index],
            proof: bounds::Proof::unsigned(0, maximum).with_domains(Domains::from([IndexDomain::Upper(data.length.identity(), 1)])),
            uniform: false, literal: false, constant: None,
        };
        let place = data.element(&index, (index.minimum(), index.maximum()));
        let index_scope = bounds::Clause::values([(Scalar::U32, index.identity(), &index.proof)]);
        let path = bounds::Clause::both(&code.builder.path, &index_scope);
        let previous = std::mem::replace(&mut code.builder.path, path);
        let release = release_element(code.builder, data, place).await;
        code.builder.path = previous;
        release?;
        unsafe { drop_plan::finish_drop_loop(ptr::from_mut(&mut code).cast(), plan, DatasetLoopCode::HOST) };
        Ok(())
    }
}

#[repr(C)]
struct CapturedUniformRangeInput {
    mask: u64,
    zero: u64,
    nonzero: u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.prefix_facts::capture_uniform_range"]
    fn capture_uniform_range(
        input: CapturedUniformRangeInput,
        observed: crate::ir::scalar_ranges::RangeInput,
        output: *mut c_void,
        append: unsafe extern "C" fn(*mut c_void, crate::ir::scalar_ranges::BitRange),
    );
}

unsafe extern "C" fn append_uniform_interval(output: *mut c_void, range: crate::ir::scalar_ranges::BitRange) {
    unsafe { &mut *output.cast::<Vec<(Bits, Bits)>>() }.push(range.into());
}

fn captured_uniform_ranges(value: &Value, path: &bounds::Clause) -> Vec<(usize, Vec<(Bits, Bits)>)> {
    let mut ranges = Vec::new();
    for (component, &(scalar, offset)) in value.ty.components.iter().enumerate() {
        if !scalar.is_integer() { continue; }
        let observed = value.component_ranges(component).to_pairs();
        let nonzero = u32::from(path.possible() && value.nonzero_bytes(offset, scalar.size(), path));
        let mut intervals = Vec::new();
        let input = CapturedUniformRangeInput { mask: scalar.bit_mask(), zero: scalar.order_bias(), nonzero };
        unsafe {
            capture_uniform_range(
                input, crate::ir::scalar_ranges::RangeInput::borrowed(&observed.as_slice()),
                ptr::from_mut(&mut intervals).cast(), append_uniform_interval,
            );
        }
        if !intervals.is_empty() {
            ranges.push((component, intervals));
        }
    }
    ranges
}

#[repr(C)]
struct CapturedLengthPair { first: usize, second: usize }

#[repr(C)]
struct CapturedLengthHost {
    same: unsafe extern "C" fn(*const c_void, usize, usize) -> u32,
    emit: unsafe extern "C" fn(*mut c_void, CapturedLengthPair),
}

struct CapturedLengths<'a, 'world> {
    builder: &'a Builder<'world>,
    datasets: &'a [(Access, &'a DataReference)],
    output: Vec<(usize, usize)>,
}

impl CapturedLengths<'_, '_> {
    unsafe extern "C" fn same(context: *const c_void, first: usize, second: usize) -> u32 {
        let state = unsafe { &*context.cast::<Self>() };
        u32::from(state.builder.lengths_equal(&state.datasets[first].1.length, &state.datasets[second].1.length))
    }

    unsafe extern "C" fn emit(context: *mut c_void, pair: CapturedLengthPair) {
        let state = unsafe { &mut *context.cast::<Self>() };
        state.output.push((pair.first, pair.second));
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.prefix_facts::collect_captured_lengths"]
    fn collect_captured_lengths(context: *mut c_void, count: usize, host: CapturedLengthHost);
    #[link_name = "bootstrap.prefix_facts::capture_elements_from"]
    fn capture_elements_from(access: Access) -> u32;
}

mod sdk_resources;
pub(super) use sdk_resources::lower_sdk_resources;

#[derive(Clone, Copy, PartialEq, Eq)]
#[allow(dead_code)]
#[repr(u32)]
enum DatasetAddressOrigin { Root, Offset, Layout, Write, Field, BorrowStride }

impl DatasetAddressOrigin {
    fn reason(self) -> GenerationReason {
        match self {
            Self::Root => GenerationReason::DatasetRootAddress,
            Self::Offset => GenerationReason::DatasetOffsetAddress,
            Self::Layout => GenerationReason::DatasetAccessLayout,
            Self::Write => GenerationReason::DatasetWriteAddress,
            Self::Field => GenerationReason::DatasetFieldLayout,
            Self::BorrowStride => GenerationReason::DatasetBorrowStrideCast,
        }
    }
}

#[allow(dead_code)]
#[repr(u32)]
enum DatasetAddressOp { Constant32, Constant64, Cast32, Cast64, ShiftLeft, ShiftRight, Or, Multiply, Add, Add32 }

#[repr(C)]
struct DatasetAddressIr {
    context: *mut c_void,
    emit: unsafe extern "C" fn(*mut c_void, DatasetAddressOrigin, DatasetAddressOp, Reg, Reg) -> Reg,
}

#[repr(C)]
struct DatasetAddressPair { registers: [Reg; 2], valid: u32 }

#[repr(C)]
struct DatasetAddressRegisters { registers: [Reg; 2] }

#[repr(C)]
struct DatasetWriteComponent { word: u32, bytes: u32 }

#[repr(C)]
struct DatasetAddressHost {
    ir: DatasetAddressIr,
    cpu_source: unsafe extern "C" fn(*mut c_void) -> u32,
    acquire: unsafe extern "C" fn(*mut c_void, Reg, u32, Reg, Reg) -> DatasetAddressPair,
}

#[repr(C)]
struct DatasetMemoryInput {
    handle: Reg,
    row: Reg,
    relative: Reg,
    stride: Reg,
    field: Reg,
    declared_stride: u32,
    direct: u32,
    write: u32,
    projected: u32,
    indexed: u32,
}

#[repr(C)]
struct DatasetMemoryAddress { registers: [Reg; 2], index: Reg, stride: u32, valid: u32 }

unsafe extern "C" {
    #[link_name = "bootstrap.operator_types::generate_dataset_root"]
    fn generate_dataset_root(root: Reg, direct: u32, host: DatasetAddressHost) -> DatasetAddressPair;

    #[link_name = "bootstrap.operator_types::generate_dataset_offset"]
    fn generate_dataset_offset(base: DatasetAddressRegisters, index: Reg, stride: Reg,
        field: Reg, ir: DatasetAddressIr) -> DatasetAddressRegisters;

    #[link_name = "bootstrap.operator_types::generate_dataset_memory"]
    fn generate_dataset_memory(input: DatasetMemoryInput, host: DatasetAddressHost,
        component: unsafe extern "C" fn(*mut c_void) -> DatasetWriteComponent) -> DatasetMemoryAddress;
}

struct DatasetAddressEmission<'a, 'w> {
    builder: &'a mut Builder<'w>,
    origins: [Option<Arc<GeneratedOrigin>>; 6],
}

impl<'a, 'w> DatasetAddressEmission<'a, 'w> {
    fn new(builder: &'a mut Builder<'w>) -> Self {
        Self { builder, origins: Default::default() }
    }

    fn emit(&mut self, source: DatasetAddressOrigin, operation: DatasetAddressOp, left: Reg, right: Reg) -> Reg {
        let origin = self.origins[source as usize].get_or_insert_with(|| Arc::new(GeneratedOrigin {
            reason: source.reason(),
            trigger: self.builder.source_site.clone().map(GenerationAnchor::Syntax),
        })).clone();
        let builder = &mut self.builder;
        let scalar = match operation {
            DatasetAddressOp::Constant32 | DatasetAddressOp::Cast32 | DatasetAddressOp::Add32 => Scalar::U32,
            _ => Scalar::U64,
        };
        let dst = builder.reg(scalar);
        let instruction = match operation {
            DatasetAddressOp::Constant32 | DatasetAddressOp::Constant64 => {
                InstKind::Constant(dst, scalar, scalar.truncate(left as Bits))
            }
            DatasetAddressOp::Cast32 | DatasetAddressOp::Cast64 => InstKind::Cast { dst, src: left },
            DatasetAddressOp::ShiftLeft => InstKind::Binary { dst, op: BinaryOp::ShiftLeft, a: left, b: right },
            DatasetAddressOp::ShiftRight => InstKind::Binary { dst, op: BinaryOp::ShiftRightLogical, a: left, b: right },
            DatasetAddressOp::Or => InstKind::Binary { dst, op: BinaryOp::Or, a: left, b: right },
            DatasetAddressOp::Multiply => InstKind::Binary { dst, op: BinaryOp::IMul, a: left, b: right },
            DatasetAddressOp::Add | DatasetAddressOp::Add32 => InstKind::Binary { dst, op: BinaryOp::IAdd, a: left, b: right },
        };
        builder.code.push(Inst::generated(instruction, origin));
        dst
    }

    unsafe extern "C" fn offset_instruction(context: *mut c_void, origin: DatasetAddressOrigin,
        operation: DatasetAddressOp, left: Reg, right: Reg) -> Reg {
        unsafe { &mut *context.cast::<Self>() }.emit(origin, operation, left, right)
    }
}

struct DatasetAccessEmission<'a, 'w, I> {
    ir: DatasetAddressEmission<'a, 'w>,
    handle: Reg,
    identity: ValueIdentity,
    span: Span,
    components: Option<I>,
    status: Result<()>,
}

impl<I: Iterator<Item = (Scalar, u32)>> DatasetAccessEmission<'_, '_, I> {
    fn host(&mut self) -> DatasetAddressHost {
        DatasetAddressHost {
            ir: DatasetAddressIr { context: ptr::from_mut(self).cast(), emit: Self::instruction },
            cpu_source: Self::cpu_source,
            acquire: Self::acquire,
        }
    }

    unsafe extern "C" fn instruction(context: *mut c_void, origin: DatasetAddressOrigin,
        operation: DatasetAddressOp, left: Reg, right: Reg) -> Reg {
        unsafe { &mut *context.cast::<Self>() }.ir.emit(origin, operation, left, right)
    }

    unsafe extern "C" fn cpu_source(context: *mut c_void) -> u32 {
        let state = unsafe { &mut *context.cast::<Self>() };
        state.status = state.ir.builder.application_cpu_source(state.identity, state.span);
        u32::from(state.status.is_ok())
    }

    unsafe extern "C" fn acquire(context: *mut c_void, start: Reg, bytes: u32, stride: Reg, count: Reg) -> DatasetAddressPair {
        let state = unsafe { &mut *context.cast::<Self>() };
        let scalar = |reg, kind| CallArgument::Value {
            #[cfg(feature = "compiler")] origin: None,
            dataset_borrow: None, ty: Ty::scalar(kind), values: vec![reg],
        };
        match state.ir.builder.emit_application_address(state.handle, state.identity,
            scalar(start, Scalar::U64), bytes, scalar(stride, Scalar::U64), scalar(count, Scalar::U32), state.span) {
            Ok(registers) => DatasetAddressPair { registers, valid: 1 },
            Err(error) => {
                state.status = Err(error);
                DatasetAddressPair { registers: [0; 2], valid: 0 }
            }
        }
    }

    fn memory(&mut self, input: DatasetMemoryInput) -> DatasetMemoryAddress {
        let host = self.host();
        unsafe { generate_dataset_memory(input, host, Self::component) }
    }

    unsafe extern "C" fn component(context: *mut c_void) -> DatasetWriteComponent {
        let state = unsafe { &mut *context.cast::<Self>() };
        match state.components.as_mut().and_then(Iterator::next) {
            Some((scalar, word)) => DatasetWriteComponent { word, bytes: scalar.size() },
            None => DatasetWriteComponent { word: 0, bytes: 0 },
        }
    }
}

unsafe extern "C" fn application_element_source(
    context: *const c_void, binding: usize,
) -> prefix::ApplicationElementSource {
    let data = unsafe { &*context.cast::<&[DataReference]>() };
    let reference = &data[binding];
    let empty = reference.length.maximum() == 0;
    prefix::ApplicationElementSource {
        layout: std::ptr::from_ref(&reference.data.ty),
        root_offset: if empty { 0 } else { reference.element_layout().0 },
        empty: u32::from(empty),
    }
}

#[repr(C)]
struct DomainWriteField {
    word: u32,
    bytes: u32,
}

#[repr(C)]
struct DomainWriteRegion {
    start: u32,
    end: u32,
    present: u32,
}

#[repr(C)]
struct DomainWriteHost {
    context: *mut c_void,
    field: unsafe extern "C" fn(*const c_void, usize) -> DomainWriteField,
    region: unsafe extern "C" fn(*mut c_void, u32) -> DomainWriteRegion,
    selected: unsafe extern "C" fn(*mut c_void, usize, u32),
}

unsafe extern "C" {
    #[link_name = "bootstrap.operator_types::project_domain_write"]
    fn project_domain_write(fields: usize, root_offset: u32, host: DomainWriteHost);
}

#[derive(Default)]
struct DomainWriteProjection {
    components: Vec<usize>,
    words: Vec<u32>,
    parts: Vec<(Scalar, u32)>,
}

impl DomainWriteProjection {
    fn new(fields: &[(Scalar, u32)], regions: &BTreeSet<(u32, u32)>, root_offset: u32) -> Self {
        struct Projection<'a> {
            fields: &'a [(Scalar, u32)],
            regions: &'a BTreeSet<(u32, u32)>,
            cursor: std::collections::btree_set::Iter<'a, (u32, u32)>,
            result: DomainWriteProjection,
        }

        unsafe extern "C" fn field(context: *const c_void, component: usize) -> DomainWriteField {
            let state = unsafe { &*context.cast::<Projection<'_>>() };
            let (scalar, word) = state.fields[component];
            DomainWriteField { word, bytes: scalar.size() }
        }

        unsafe extern "C" fn region(context: *mut c_void, restart: u32) -> DomainWriteRegion {
            let state = unsafe { &mut *context.cast::<Projection<'_>>() };
            if restart != 0 {
                state.cursor = state.regions.iter();
            }
            match state.cursor.next() {
                Some(&(start, end)) => DomainWriteRegion { start, end, present: 1 },
                None => DomainWriteRegion { start: 0, end: 0, present: 0 },
            }
        }

        unsafe extern "C" fn selected(context: *mut c_void, component: usize, root_word: u32) {
            let state = unsafe { &mut *context.cast::<Projection<'_>>() };
            state.result.components.push(component);
            state.result.words.push(root_word);
            state.result.parts.push(state.fields[component]);
        }

        let mut state = Projection { fields, regions, cursor: regions.iter(), result: Self::default() };
        let host = DomainWriteHost { context: ptr::from_mut(&mut state).cast(), field, region, selected };
        unsafe { project_domain_write(fields.len(), root_offset, host) };
        state.result
    }
}

#[repr(C)]
struct DatasetIoExtent { fields: usize, words: usize, values: usize }

#[repr(C)]
struct DatasetLoadHost {
    address_host: DatasetAddressHost,
    load: unsafe extern "C" fn(*mut c_void, DatasetMemoryAddress, usize, u32),
}

#[repr(C)]
struct DatasetStoreHost {
    address_host: DatasetAddressHost,
    field_width: unsafe extern "C" fn(*const c_void, usize) -> u32,
    mark_word: unsafe extern "C" fn(*mut c_void, u32) -> u32,
    zero: unsafe extern "C" fn(*mut c_void) -> Reg,
    store: unsafe extern "C" fn(*mut c_void, DatasetMemoryAddress, usize, Reg, u32),
}

#[allow(dead_code)]
#[repr(u32)]
enum DatasetStoreResult { Complete, Duplicate, Access }

unsafe extern "C" {
    #[link_name = "bootstrap.operator_types::generate_application_loads"]
    fn generate_application_loads(input: DatasetMemoryInput, words: *const u32,
        extent: DatasetIoExtent, host: DatasetLoadHost);

    #[link_name = "bootstrap.operator_types::generate_application_stores"]
    fn generate_application_stores(input: DatasetMemoryInput, words: *const u32,
        extent: DatasetIoExtent, host: DatasetStoreHost) -> DatasetStoreResult;
}

type DatasetElementAddress<'a, 'w> = DatasetAccessEmission<'a, 'w, std::iter::Empty<(Scalar, u32)>>;

enum DatasetElementValues<'a> {
    Load(&'a Ty, Vec<Reg>),
    Store(&'a Value, BTreeSet<u32>),
}

struct DatasetElementEmission<'a, 'w> {
    access: DatasetElementAddress<'a, 'w>,
    values: DatasetElementValues<'a>,
    generation: Option<Arc<GeneratedOrigin>>,
}

impl<'a, 'w> DatasetElementEmission<'a, 'w> {
    fn new(builder: &'a mut Builder<'w>, handle: Reg, identity: ValueIdentity, span: Span,
        values: DatasetElementValues<'a>, generation: Option<Arc<GeneratedOrigin>>) -> Self {
        Self {
            access: DatasetElementAddress {
                ir: DatasetAddressEmission::new(builder), handle, identity, span,
                components: None, status: Ok(()),
            },
            values,
            generation,
        }
    }

    fn host(&mut self) -> DatasetAddressHost {
        DatasetAddressHost {
            ir: DatasetAddressIr { context: ptr::from_mut(self).cast(), emit: Self::address_instruction },
            cpu_source: Self::cpu_source,
            acquire: Self::acquire,
        }
    }

    unsafe extern "C" fn address_instruction(context: *mut c_void, origin: DatasetAddressOrigin,
        operation: DatasetAddressOp, left: Reg, right: Reg) -> Reg {
        unsafe { &mut *context.cast::<Self>() }.access.ir.emit(origin, operation, left, right)
    }

    unsafe extern "C" fn cpu_source(context: *mut c_void) -> u32 {
        let state = unsafe { &mut *context.cast::<Self>() };
        unsafe { DatasetElementAddress::cpu_source(ptr::from_mut(&mut state.access).cast()) }
    }

    unsafe extern "C" fn acquire(context: *mut c_void, at: Reg, bytes: u32, stride: Reg, count: Reg) -> DatasetAddressPair {
        let state = unsafe { &mut *context.cast::<Self>() };
        unsafe { DatasetElementAddress::acquire(ptr::from_mut(&mut state.access).cast(), at, bytes, stride, count) }
    }

    fn emit(&mut self, kind: InstKind) {
        let builder = &mut self.access.ir.builder;
        if let Some(origin) = &self.generation {
            builder.code.push(Inst::generated(kind, origin.clone()));
        } else {
            builder.emit(kind);
        }
    }

    unsafe extern "C" fn load(context: *mut c_void, address: DatasetMemoryAddress, ordinal: usize, word: u32) {
        let state = unsafe { &mut *context.cast::<Self>() };
        let DatasetElementValues::Load(ty, outputs) = &mut state.values else { unreachable!() };
        let dst = state.access.ir.builder.reg(ty.components[ordinal].0);
        outputs.push(dst);
        state.emit(InstKind::ViewLoad {
            dst, address: address.registers, index: address.index,
            stride: ElementStride::Constant(u64::from(address.stride)), word,
        });
    }

    unsafe extern "C" fn field_width(context: *const c_void, ordinal: usize) -> u32 {
        let state = unsafe { &*context.cast::<Self>() };
        let DatasetElementValues::Store(value, _) = &state.values else { unreachable!() };
        value.ty.components[ordinal].0.size()
    }

    unsafe extern "C" fn mark_word(context: *mut c_void, word: u32) -> u32 {
        let state = unsafe { &mut *context.cast::<Self>() };
        let DatasetElementValues::Store(_, seen) = &mut state.values else { unreachable!() };
        u32::from(seen.insert(word))
    }

    unsafe extern "C" fn zero(context: *mut c_void) -> Reg {
        let state = unsafe { &mut *context.cast::<Self>() };
        state.access.ir.builder.constant_with_origin(Scalar::U32, 0, state.generation.clone()).regs[0]
    }

    unsafe extern "C" fn store(context: *mut c_void, address: DatasetMemoryAddress, ordinal: usize, zero: Reg, word: u32) {
        let state = unsafe { &mut *context.cast::<Self>() };
        let DatasetElementValues::Store(value, _) = &state.values else { unreachable!() };
        state.emit(InstKind::StoreIndexed {
            source: IndexedSource::View {
                address: address.registers, index: address.index,
                stride: ElementStride::Constant(u64::from(address.stride)),
            },
            offset: zero, word, value: value.regs[ordinal],
        });
        state.access.ir.origins = Default::default();
    }
}

#[allow(dead_code)]
#[repr(u32)]
enum DatasetDescriptorKind { Domain, Handle, Address }

#[repr(C)]
struct DatasetDescriptorAbi {
    widths: [u32; 4],
    offsets: [u32; 4],
    size: u32,
    alignment: u32,
    count: u32,
    kind: DatasetDescriptorKind,
}

impl DatasetDescriptorAbi {
    fn ty(self) -> Ty {
        let mut ty = Ty::unit();
        ty.name = match self.kind {
            DatasetDescriptorKind::Domain => "__blink_domain_dataset",
            DatasetDescriptorKind::Handle => "__blink_borrowed_dataset",
            DatasetDescriptorKind::Address => "__blink_address_dataset",
        }.into();
        ty.size = self.size;
        ty.align = self.alignment;
        ty.components = self.widths.into_iter().zip(self.offsets).take(self.count as usize)
            .map(|(width, offset)| (if width == 8 { Scalar::U64 } else { Scalar::U32 }, offset)).collect();
        ty
    }
}

#[allow(dead_code)]
#[repr(u32)]
enum DatasetLayoutValueKind { Existing, Constant, Field }

#[repr(C)]
struct DatasetLayoutValue { reg: Reg, bits: u32, kind: DatasetLayoutValueKind }

impl DatasetLayoutValue {
    fn value(self, previous: Option<&Value>) -> Value {
        let (uniform, constant) = match self.kind {
            DatasetLayoutValueKind::Existing => return previous.unwrap().clone(),
            DatasetLayoutValueKind::Constant => (true, Some(vec![Bits::from(self.bits)])),
            DatasetLayoutValueKind::Field => (previous.is_none_or(|value| value.uniform), None),
        };
        Value { ty: Ty::scalar(Scalar::U32), regs: vec![self.reg], proof: bounds::Proof::default(),
            literal: false, uniform, constant }
    }
}

#[repr(C)]
struct DatasetFieldInput {
    stride: Reg,
    offset: Reg,
    size: u32,
    alignment: u32,
    field: u32,
    projected: u32,
    with_stride: u32,
}

#[repr(C)]
struct DatasetFields { stride: DatasetLayoutValue, offset: DatasetLayoutValue }

#[repr(C)]
struct DatasetDescriptorInput {
    root: Reg,
    length: Reg,
    stride: Reg,
    offset: Reg,
    root_wide: u32,
    stride_wide: u32,
    needs_root_wide: u32,
    needs_stride_wide: u32,
}

#[repr(C)]
struct DatasetStorageRoot { reg: Reg, valid: u32 }

#[repr(C)]
struct DatasetDescriptor { registers: [Reg; 4], valid: u32 }

unsafe extern "C" {
    #[link_name = "bootstrap.operator_types::dataset_descriptor_abi"]
    fn dataset_descriptor_abi(access: u32, invocation: u32, domain_argument: u32) -> DatasetDescriptorAbi;

    #[link_name = "bootstrap.operator_types::generate_dataset_fields"]
    fn generate_dataset_fields(input: DatasetFieldInput, ir: DatasetAddressIr) -> DatasetFields;

    #[link_name = "bootstrap.operator_types::generate_dataset_descriptor"]
    fn generate_dataset_descriptor(input: DatasetDescriptorInput, ir: DatasetAddressIr,
        storage_root: unsafe extern "C" fn(*mut c_void) -> DatasetStorageRoot) -> DatasetDescriptor;

    #[link_name = "bootstrap.operator_types::generate_dataset_domain"]
    fn generate_dataset_domain(root: Reg, field: Reg) -> DatasetAddressRegisters;

    #[link_name = "bootstrap.operator_types::generate_dataset_stride_words"]
    fn generate_dataset_stride_words(stride: Reg, ir: DatasetAddressIr) -> DatasetAddressRegisters;
}

struct DatasetDescriptorEmission<'a, 'w> {
    ir: DatasetAddressEmission<'a, 'w>,
    data: &'a DataReference,
    span: Span,
    status: Result<()>,
}

impl DatasetDescriptorEmission<'_, '_> {
    unsafe extern "C" fn instruction(context: *mut c_void, origin: DatasetAddressOrigin,
        operation: DatasetAddressOp, left: Reg, right: Reg) -> Reg {
        unsafe { &mut *context.cast::<Self>() }.ir.emit(origin, operation, left, right)
    }

    unsafe extern "C" fn storage_root(context: *mut c_void) -> DatasetStorageRoot {
        let state = unsafe { &mut *context.cast::<Self>() };
        let builder = &mut state.ir.builder;
        let frame = match builder.application_frame(state.span) {
            Ok(frame) => frame,
            Err(error) => {
                state.status = Err(error);
                return DatasetStorageRoot { reg: 0, valid: 0 };
            }
        };
        let origin = Arc::new(GeneratedOrigin {
            reason: GenerationReason::DatasetStorageAddress,
            trigger: builder.source_site.clone().map(GenerationAnchor::Syntax),
        });
        let reg = builder.reg(Scalar::U64);
        builder.code.push(Inst::generated(runtime_call("storage_address",
            vec![argument(frame), argument(state.data.root.clone())], Some(Ty::scalar(Scalar::U64)),
            vec![reg], None, None).kind, origin));
        DatasetStorageRoot { reg, valid: 1 }
    }
}

pub(super) struct TaskOutputSelection<'a> {
    pub(super) base: u32,
    pub(super) guard: &'a outputs::TaskGuard,
    pub(super) owners: Vec<(u32, &'a Ty)>,
}
#[derive(Default)]
pub(super) struct Context {
    pub frame: Option<Vec<Reg>>,
    pub range: bool,
}
#[repr(C, u32)]
#[derive(PartialEq, Eq)]
pub(super) enum Ownership {
    Moved = 0,
    Owned = 1,
    Borrowed = 2,
    Conditional(owned_presence::PresenceNode) = 3,
}
// Current element facts belong to this Data, including conditional cleanup
// premises supplied by a real input declaration. They are not type invariants.
#[derive(Clone,Default)]
pub(super) enum ElementFacts {
    #[default]
    Unknown,
    Input(bounds::Condition),
    Known(Box<returns::Returned>),
    Cleanup(bounds::Condition),
    Common(Box<ElementFacts>,Box<ElementFacts>),
    Selected(Box<bounds::Condition>,Box<ElementFacts>,Box<ElementFacts>),
}
impl ElementFacts {
    pub(super) fn scalar_component(&self, component: usize) -> Option<bounds::Proof> {
        match self {
            Self::Known(model) => model.view_value().map(|value| {
                bounds::Proof::capture_selected(value, &[component], value.ty.components.len())
            }),
            Self::Unknown | Self::Input(_) | Self::Cleanup(_) => Some(bounds::Proof::default()),
            Self::Common(left, right) => Self::join_scalar_component(left, right, component, None),
            Self::Selected(when, left, right) => {
                Self::join_scalar_component(left, right, component, Some(when))
            }
        }
    }

    fn join_scalar_component(
        left: &Self, right: &Self, component: usize, when: Option<&bounds::Condition>,
    ) -> Option<bounds::Proof> {
        let mut proof = left.scalar_component(component)?;
        proof.join_condition(&right.scalar_component(component)?, 1, when);
        Some(proof)
    }

    pub(super) fn known(&self)->Option<&returns::Returned>{match self{Self::Known(value)=>Some(value),Self::Unknown|Self::Input(_)|Self::Cleanup(_)|Self::Common(..)|Self::Selected(..)=>None}}
    pub(super) fn known_mut(&mut self)->Option<&mut returns::Returned>{match self{Self::Known(value)=>Some(value),Self::Unknown|Self::Input(_)|Self::Cleanup(_)|Self::Common(..)|Self::Selected(..)=>None}}
    pub(super) fn common(self,other:Self)->Self {match(self,other){
        (Self::Unknown,_)|(_,Self::Unknown)=>Self::Unknown,
        (Self::Input(a),Self::Input(b))=>Self::Input(a.logical(b,false)),
        (Self::Known(mut a),Self::Known(b))=>{a.join(*b,true,None);Self::Known(a)},
        (Self::Cleanup(a),Self::Cleanup(b))=>Self::Cleanup(a.logical(b,false)),
        (a,b)=>Self::Common(Box::new(a),Box::new(b)),
    }}
    pub(super) fn selected(self, other: Self, when: &bounds::Condition) -> Self {
        self.join_selected(other, when, None)
    }
    pub(super) fn retain_side(
        mut self, mut other: Self, take_right: bool, presence: Option<&owned_presence::Presence>,
    ) -> Self {
        if let Some(presence) = presence
            && let (Some(left), Some(right)) = (self.known_mut(), other.known_mut())
        {
            left.merge_retained_presence(right, presence, take_right);
        }
        if take_right { other } else { self }
    }
    pub(super) fn join_selected(
        self, other: Self, when: &bounds::Condition, presence: Option<&owned_presence::Presence>,
    ) -> Self {
        if let Some(truth) = when.boolean_constant() {
            return self.retain_side(other, !truth, presence);
        }
        match(self,other){
            (Self::Unknown,Self::Unknown)=>Self::Unknown,
            (Self::Input(a),Self::Input(b))=>Self::Input(bounds::Condition::branch(when.clone(),a,b)),
            (Self::Known(mut a), Self::Known(b)) => {
                if let Some(presence) = presence {
                    a.join_with_presence(*b, true, Some(when), Some(presence));
                } else {
                    a.join_element(*b, when);
                }
                Self::Known(a)
            },
            (Self::Cleanup(a),Self::Cleanup(b))=>Self::Cleanup(bounds::Condition::branch(when.clone(),a,b)),
            (Self::Cleanup(a),Self::Unknown)=>Self::Cleanup(when.clone().logical(a,false)),
            (Self::Unknown,Self::Cleanup(b))=>Self::Cleanup(when.clone().negate().logical(b,false)),
            (a,b)=>Self::Selected(Box::new(when.clone()),Box::new(a),Box::new(b)),
        }
    }
    pub(super) fn map(self,values:&mut impl FnMut(Box<returns::Returned>)->Box<returns::Returned>,conditions:&mut impl FnMut(bounds::Condition)->bounds::Condition)->Self {match self{
        Self::Unknown=>Self::Unknown,
        Self::Input(when)=>Self::Input(conditions(when)),
        Self::Known(value)=>Self::Known(values(value)),
        Self::Cleanup(when)=>Self::Cleanup(conditions(when)),
        Self::Common(a,b)=>a.map(values,conditions).common(b.map(values,conditions)),
        Self::Selected(when,a,b)=>{let when=conditions(*when);a.map(values,conditions).selected(b.map(values,conditions),&when)},
    }}
}

// CPU 应用的私有资源描述由原绑定持有，不铺进每层设备表达式的按值载荷。
pub(super) type Data = Box<DataPayload>;
#[derive(Clone)]
pub(super) struct DataPayload {
    // Frame-owned storage has a u32 handle; an Invocation read/atomic borrow has its actual u64 storage address.
    pub root: Value,
    pub place: Option<Place>,
    pub initialization: Option<Position>,
    pub ty: Ty,
    pub length: Value,
    pub ownership: Ownership,
    pub access: Access,
    pub count: Option<u32>,
    pub residency: residency::Residency,
    pub layout: DataLayout,
    // Element facts do not own storage, initialization, resource access or lifetime.
    pub elements: ElementFacts,
    pub prefixes: prefix::Fields,
}
impl DataPayload {
    pub(super) fn owns_write_elements(&self) -> bool {
        self.ownership == Ownership::Borrowed && self.access == Access::Write
            && self.ty.owns_resources()
    }

    pub(super) fn returns_loan_on_error(&self) -> bool {
        self.ownership == Ownership::Borrowed && self.access == Access::InOut
            && matches!(self.layout, DataLayout::Parameter { .. })
            && matches!(self.elements, ElementFacts::Known(_) | ElementFacts::Common(..) | ElementFacts::Selected(..))
            && self.ty.owns_resources()
    }

    pub(super) fn permits(&self, access: Access) -> bool {
        if self.access == Access::Value { unreachable!(); }
        unsafe { application_dataset_permits(self.access, access) }
    }
}
impl Binding {
    pub(super) fn any_application_resource<'a>(&'a self, mut visit: impl FnMut(&'a Data) -> bool) -> bool {
        match self {
            Self::ApplicationData(data) => visit(data),
            Self::DataReference(data) => visit(&data.data),
            Self::OwnedValue(value) => value.any_resource(&mut visit),
            _ => false,
        }
    }

    pub(super) fn application_resources(&self) -> Vec<&Data> {
        let mut resources = Vec::new();
        self.any_application_resource(|data| {
            resources.push(data);
            false
        });
        resources
    }
}
// 更新描述只属于原共同元素模型，不成为运行期状态。
pub(super) enum ElementUpdate<'a> {
    Unknown,
    Bytes {
        effect: &'a address::MemoryEffect,
        index: Option<(bounds::Operand, (u32, u32))>,
        written_bindings: &'a BTreeMap<ValueIdentity, bounds::Proof>,
    },
    Element { proof: &'a bounds::Proof, index: Option<(bounds::Operand,(u32,u32))>, when: Option<&'a bounds::Condition> },
    WholeFacts(&'a bounds::Proof),
}
// 动态数组借用携带实际可能的资源叶；这些来源只用于编译期别名和存活期。
#[derive(Clone)]
pub(super) struct DataReference {
    pub data: Data,
    pub sources: Vec<ValueIdentity>,
    pub projection: Vec<usize>,
}
enum DomainCallArgument {
    Dataset(usize),
    Uniform(Value),
    Texture(CallArgument),
}

#[repr(C)]
struct ApplicationDatasetHost {
    context: *mut c_void,
    resident: unsafe extern "C" fn(*mut c_void) -> u32,
    initialized: unsafe extern "C" fn(*mut c_void) -> u32,
}

#[allow(dead_code)]
#[repr(u32)]
enum ApplicationDatasetCheck { Complete, Access, Residency, Initialization }

#[repr(C)]
struct ApplicationInputCount { value: u32, known: u32 }

impl From<Option<u32>> for ApplicationInputCount {
    fn from(count: Option<u32>) -> Self {
        Self { value: count.unwrap_or_default(), known: u32::from(count.is_some()) }
    }
}

#[repr(C)]
struct ApplicationBufferInput {
    required_type: *const Ty,
    actual_type: *const Ty,
    required_count: ApplicationInputCount,
    actual_count: ApplicationInputCount,
}

#[repr(C)]
struct ApplicationInputCounts { lengths: usize, buffers: usize, arguments: usize, uniforms: usize }

#[repr(C)]
struct ApplicationInputsHost {
    context: *mut c_void,
    same_length: unsafe extern "C" fn(*const c_void, usize) -> u32,
    buffer: unsafe extern "C" fn(*const c_void, usize) -> ApplicationBufferInput,
    actual_uniform: unsafe extern "C" fn(*const c_void, usize) -> *const Ty,
    required_uniform: unsafe extern "C" fn(*const c_void, usize) -> *const Ty,
    same_type: unsafe extern "C" fn(*mut c_void, *const Ty, *const Ty) -> u32,
}

#[allow(dead_code)]
#[repr(u32)]
enum ApplicationInputCheck { Complete, Length, Type, Shape }

unsafe extern "C" {
    #[link_name = "bootstrap.function_inputs::application_dataset_permits"]
    fn application_dataset_permits(actual: Access, required: Access) -> bool;
    #[link_name = "bootstrap.function_inputs::check_application_dataset"]
    fn check_application_dataset(actual: Access, required: Access, host: ApplicationDatasetHost) -> ApplicationDatasetCheck;
    #[link_name = "bootstrap.function_inputs::check_application_inputs"]
    fn check_application_inputs(counts: ApplicationInputCounts, host: ApplicationInputsHost) -> ApplicationInputCheck;
}

#[derive(Clone)]
pub(super) enum DataLayout {
    Declared,
    Parameter { parameter:usize, stride:Value, offset:Value },
}
#[derive(Clone,Copy,PartialEq,Eq)]
pub(super) enum DataStride {
    Declared(u32),
    Parameter { stride:Reg, offset:Reg },
}

crate::module::codec::variants!(DataStride{0=>Declared(stride),1=>Parameter{stride,offset}});

impl std::ops::Deref for DataReference {
    type Target = Data;
    fn deref(&self) -> &Data {
        &self.data
    }
}
impl DataReference {
    pub(super) fn direct(data: Data) -> Self {
        let sources = vec![data.root.identity()];
        Self { data, sources, projection:Vec::new() }
    }
    pub(super) fn element(&self, index: &Value, range: (u32, u32)) -> Place {
        let (field, ty) = self.element_layout();
        Builder::projected_application_element(&self.data, index, range, ty, field, self.sources.clone())
    }
    pub(super) fn element_layout(&self)->(u32,&Ty){
        owned_records::field_layout(&self.data.ty,&self.projection)
    }
    pub(super) fn components(&self) -> Vec<usize> {
        owned_records::path_components(&self.data.ty, &self.projection)
    }
    pub(super) fn words(&self) -> Vec<u32> {
        let (field, ty) = self.element_layout();
        projected_application_words(ty, field)
    }
}

pub(super) fn dataset_origin(data:&Data,field:u32,ty:&Ty,initialized:bool)->address::Origin {
    address::Origin {
        root:address::Root::Resource{borrow:view::resource_borrow(data),index:None},base:address::Layout::of(&data.ty),layout:address::Layout::of(ty),
        words:projected_application_words(ty, field).into(),positions:Default::default(),
        writable:data.access.writes(),initialized:vec![initialized;ty.components.len()].into(),
    }
}

#[allow(dead_code)]
#[repr(u32)]
enum ApplicationIndexStep {
    Start, Cpu, Hold, Evaluate, Release, Validate, Bounds, ElementKind,
    Observe, Expression, Normalize, Place, End,
}

#[derive(Clone, Copy, Default)]
#[repr(C)]
struct ApplicationIndexFacts { present: u32, owns: u32, expression: u32 }

#[repr(C)]
struct ApplicationElementStride { stride: Reg, offset: Reg, declared: u32, parameter: u32 }

unsafe extern "C" {
    #[link_name = "bootstrap.operator_types::application_index_step"]
    fn application_index_step(previous: ApplicationIndexStep, facts: ApplicationIndexFacts) -> ApplicationIndexStep;

    #[link_name = "bootstrap.operator_types::application_element_stride"]
    fn application_element_stride(root_size: u32, alignment: u32, parameter: u32,
        stride: Reg, offset: Reg) -> ApplicationElementStride;

    #[link_name = "bootstrap.operator_types::application_field_words"]
    fn application_field_words(field: u32, count: usize, layout: *const c_void, output: *mut u32,
        word: unsafe extern "C" fn(*const c_void, usize) -> u32);
}

unsafe extern "C" fn application_component_word(layout: *const c_void, index: usize) -> u32 {
    unsafe { (&*layout.cast::<Ty>()).components[index].1 }
}

fn projected_application_words(ty: &Ty, field: u32) -> Vec<u32> {
    let count = ty.components.len();
    let mut words = Vec::with_capacity(count);
    // B writes one byte offset per component in the original type order.
    unsafe {
        application_field_words(field, count, ptr::from_ref(ty).cast(), words.as_mut_ptr(), application_component_word);
        words.set_len(count);
    }
    words
}

fn application_data_stride(data: &Data) -> DataStride {
    let (parameter, stride, offset) = match &data.layout {
        DataLayout::Declared => (0, 0, 0),
        DataLayout::Parameter { stride, offset, .. } => (1, stride.regs[0], offset.regs[0]),
    };
    let layout = unsafe { application_element_stride(data.ty.size, data.ty.align, parameter, stride, offset) };
    if layout.parameter != 0 {
        DataStride::Parameter { stride: layout.stride, offset: layout.offset }
    } else {
        DataStride::Declared(layout.declared)
    }
}

impl effects::StorageWrite {
    pub(super) fn includes_root(&self, builder: &Builder<'_>, root: Reg) -> bool {
        let loads = ApplicationLoads(builder);
        unsafe { source_storage_includes_root(loads.register_source(), REGISTER_HOST, *self, root) != 0 }
    }
}

// Numeric snapshots query the original emitted operations, including the outer
// IR owned by active loop contexts. Loop write inputs describe future backedges;
// no loaded-value or memory-version state is retained beside IR and Proof.
struct ApplicationLoads<'a,'w>(&'a Builder<'w>);

impl ApplicationLoads<'_, '_> {
    fn len(&self)->usize {self.0.loop_contexts.iter().map(|context|context.outer.len()).sum::<usize>()+self.0.code.len()}
    fn storage_writes(&self, writes: &effects::LoopWrites, root: Option<Reg>, range: Option<std::ops::Range<u128>>) -> bool {
        let bytes = range.as_ref().map(Into::into).unwrap_or_default();
        unsafe {
            source_storage_changes(self.register_source(), REGISTER_HOST, writes.into(),
                AddressWord::from_option(root), bytes, u32::from(range.is_some())) != 0
        }
    }

    fn register_source(&self) -> SnapshotSource {
        SnapshotSource {
            context: ptr::from_ref(self).cast(),
            blocks: self.0.loop_contexts.len() + 1,
            instructions: self.len(),
            registers: dataflow::Span::slice(&self.0.registers),
        }
    }

    fn constant(&self, reg: Reg) -> Option<Bits> {
        let value = unsafe { source_register_constant(self.register_source(), REGISTER_HOST, reg) };
        (value.present != 0).then_some(value.value as Bits)
    }

    fn same(&self, left: Reg, right: Reg) -> bool {
        unsafe { source_register_equal(self.register_source(), REGISTER_HOST, left, right) != 0 }
    }
    fn frame_root(&self, address: [Reg; 2]) -> Option<Reg> {
        unsafe { source_frame_root(self.register_source(), REGISTER_HOST, address.into()) }.option()
    }

    fn allocated(&self, root: Reg) -> bool {
        unsafe { source_allocated(self.register_source(), REGISTER_HOST, root) != 0 }
    }

    // The original World resolves requested element types. B orders source and
    // parent traversal and emits the corresponding locations into this frame.
    async fn resource_storage(
        &self, input: &Data, resource: &view::Borrow,
    ) -> Result<Option<Vec<ResourceLocation>>> {
        let resource = resource.restricted(&self.0.path);
        let root_matched = u32::from(view::resource_borrow(input).restricted(&self.0.path) == resource);
        let unresolved = u32::from(!resource.inputs.is_empty() || !resource.calls.is_empty());
        let mut context = ResourceStorageContext {
            loads: self, edges: resource.sources.into_entries(), edge: None, parents: None,
            parent: None, element: None, output: Vec::new(),
        };
        let mut cursor = ResourceStorageCursor::default();
        loop {
            let host = context.host();
            let need = unsafe {
                source_resource_storage_step(&mut cursor, self.register_source(), REGISTER_HOST, host, root_matched, unresolved)
            };
            match need {
                ResourceStorageNeed::Root => {
                    let location = effects::StorageWrite::frame(input.root.regs[0]);
                    return Ok(Some(vec![(location, input.ty.clone(), input.layout.clone())]));
                }
                ResourceStorageNeed::ResolveParent => {
                    let parent = &context.edge.as_ref().unwrap().parent;
                    let locations = unsafe { self.0.world.call(self.resource_storage(input, parent)).await }?;
                    context.parents = locations.map(Vec::into_iter);
                }
                ResourceStorageNeed::ResolveElement => {
                    // The active parent owns the requested TypeName until B emits the row.
                    let reference = unsafe { &*cursor.request };
                    let value = unsafe { self.0.world.call(self.0.world.ty(reference, &self.0.scope.source(),
                        self.0.scope.span(), &self.0.scope.module(), &self.0.scope.imports())).await }?;
                    context.element = Some(value);
                }
                ResourceStorageNeed::Complete => return Ok(Some(context.output)),
                ResourceStorageNeed::Unavailable => return Ok(None),
            }
        }
    }
    fn store_overlaps(
        &self, read: &IndexedSource, read_word: u32, read_scalar: Scalar,
        source: &IndexedSource, offset: Option<Reg>, word: u32, scalar: Scalar,
    ) -> bool {
        let read = IndexedByteAccess { source: dataflow::Node::indexed(read), word: read_word, width: read_scalar.size() };
        let target = IndexedByteAccess { source: dataflow::Node::indexed(source), word, width: scalar.size() };
        unsafe {
            source_store_overlap(read, target, dataflow::Span::slice(offset.as_slice()),
                self.register_source(), REGISTER_HOST) != 0
        }
    }

    fn call_memory_writes(&self, call: &Call, related: bool, mut writes: impl FnMut(&view::Borrow) -> bool) -> bool {
        if let Some(first) = call.memory_use {
            return self.0.view_model.call_memory_writes(first, related, |borrow| {
                writes(&self.0.current_address_borrow(borrow))
            });
        }
        match unsafe { source_call_fallback(dataflow::Node::call(call), dataflow::HOST) } {
            ApplicationCallEffect::Preserves => false,
            ApplicationCallEffect::Writes => true,
            ApplicationCallEffect::FunctionContract => {
                let CallTarget::Defined(name) = &call.target else { unreachable!() };
                !self.0.functions.writes_only_references(name)
            }
        }
    }
    fn writes_local(&self, inst: &Inst, slot: usize) -> bool {
        let context = LocalWrite { loads: self, slot };
        let query = WriteQuery::of(&context, WriteQueryKind::Local, Some(slot));
        let host = WriteHost { ir: dataflow::HOST, overlaps: local_call_write };
        unsafe { source_instruction_writes(ptr::from_ref(inst).cast(), query, host) != 0 }
    }
    fn writes(&self,inst:&Inst,load:&Inst)->bool {
        match &load.kind {
            InstKind::Load{dst,binding,index,word}=>self.writes_indexed(inst,&IndexedSource::Data{binding:*binding,index:*index},*word,self.0.registers[*dst]),
            InstKind::ViewLoad{dst,address,index,stride,word}=>self.writes_indexed(inst,&IndexedSource::View{address:*address,index:*index,stride:*stride},*word,self.0.registers[*dst]),
            _=>false,
        }
    }
    fn writes_indexed(&self, inst: &Inst, read: &IndexedSource, word: u32, scalar: Scalar) -> bool {
        let context = IndexedWrite { loads: self, read, word, scalar };
        let query = WriteQuery::of(&context, WriteQueryKind::Indexed, None);
        let host = WriteHost { ir: dataflow::HOST, overlaps: indexed_write };
        unsafe { source_instruction_writes(ptr::from_ref(inst).cast(), query, host) != 0 }
    }
    fn index_equal(&self, reg: Reg, index: &Value, path: &bounds::Clause, env: &BTreeMap<String, Binding>) -> bool {
        if self.same(reg, index.regs[0]) { return true; }
        let ty = Ty::scalar(Scalar::U32);
        let proof = bounds::scoped_proof(&ty, bounds::Proof::default().with_identity(ValueIdentity::Register(reg)), path, env);
        let value = Value { ty, regs: vec![reg], proof, literal: false, uniform: false, constant: self.constant(reg).map(|value| vec![value]) };
        bounds::Condition::comparison(Comparison::Equal, &value, index).truth_in(path) == Some(true)
    }
    fn same_position(&self, a: &IndexedSource, b: &IndexedSource, exact_index: bool) -> bool {
        unsafe {
            source_same_position(self.register_source(), REGISTER_HOST,
                dataflow::Node::indexed(a), dataflow::Node::indexed(b), u32::from(exact_index)) != 0
        }
    }

    fn stored_position<'a>(&self, code: &'a [Inst], data: &Data, index: &Value, word: u32, scalar: Scalar, state: &flow::LoopState, writes: &effects::LoopWrites) -> Option<&'a IndexedSource> {
        let query = StoredPositionQuery { builder: self.0, data, index, state, writes };
        let scalar = crate::ir::layout::ScalarCode::from(scalar) as u32;
        // B returns a source borrowed from the original store or call reference in code.
        unsafe {
            source_stored_position(
                dataflow::Span::slice(code), dataflow::Span::slice(&self.0.registers), word, scalar,
                ptr::from_ref(&query).cast(), STORED_POSITION_HOST,
            ).as_ref()
        }
    }
    fn field_store(&self, source: &IndexedSource, word: u32, scalar: Scalar, inst: &Inst, exact_index: bool) -> Option<Reg> {
        let InstKind::StoreIndexed { source: written, offset, word: at_word, value } = &inst.kind else { return None; };
        (self.constant(*offset) == Some(0) && *at_word == word && self.0.registers[*value] == scalar && self.same_position(source, written, exact_index)).then_some(*value)
    }
    fn current_reference_writes(&self, call: &Call, source: &IndexedSource, word: u32, scalar: Scalar) -> bool {
        let CallTarget::Defined(name)=&call.target else { return false; };
        self.0.functions.writes_only_references(name) && call.arguments.iter().all(|argument| {
            let CallArgument::Reference { ty, access, address, .. }=argument else { return true; };
            if !access.writes() { return true; }
            let ir::CallStorage::Indexed(written)=&address.storage else { return true; };
            !ty.components.iter().any(|(part,at)|self.store_overlaps(source,word,scalar,written,address.offset,address.word+at,*part))
                || address.offset.is_none_or(|offset|self.constant(offset)==Some(0)) && self.same_position(source,written,true)
        })
    }
    fn stored_write(
        &self, inst: &Inst, current: bounds::Proof, data: &Data, source: &IndexedSource,
        word: u32, scalar: Scalar, path: &bounds::Clause, state: &flow::LoopState,
    ) -> bounds::Proof {
        if let InstKind::Call(call @ Call{target:CallTarget::Defined(name),..}) = &inst.kind
            && self.current_reference_writes(call, source, word, scalar)
            && self.writes_indexed(inst, source, word, scalar)
        {
            let contract=&self.0.functions.units[name].as_ref().unwrap().contract;
            let mut common:Option<bounds::Proof>=None;
            if let Some((_, invocation)) = call.memory_use.and_then(|memory| self.0.view_model.call_at_memory(memory, false)) {
                for (identity,storage) in &invocation.arguments {
                    let ValueIdentity::ParameterStorage(index)=identity else{continue};
                    for source in &storage.view_borrow(0).sources {
                        let view::Source::Position(origin)=source else{continue};
                        if !matches!(&origin.root,address::Root::Resource{borrow:root,..}if self.0.application_element_scopes(&[],root,data,(path,&state.env)).into_iter().any(|(scope,complete,_)|scope.is_empty()&&complete)){continue;}
                        for (component,_) in origin.words.iter().enumerate().filter(|(component,at)|**at==word&&origin.layout.parts[*component].0==scalar){
                            let proof=contract.written.get(*index).and_then(Option::as_ref).map(|written|{
                                let value=self.0.returned_storage(written);
                                bounds::Proof::capture_selected(&value, &[component], value.regs.len()).at_call(&invocation.arguments)
                            }).unwrap_or_default();
                            if let Some(common)=&mut common{common.join_condition(&proof,1,None);}else{common=Some(proof);}
                        }
                    }
                }
            }
            common.unwrap_or_default()
        } else if let Some(value) = self.field_store(source, word, scalar, inst, true) {
            bounds::Proof::capture(&Value {
                ty: Ty::scalar(scalar), regs: vec![value],
                proof: bounds::scoped_proof(&Ty::scalar(scalar), bounds::Proof::default().with_identity(ValueIdentity::Register(value)), path, &state.env),
                literal: false, uniform: false, constant: self.constant(value).map(|bits| vec![bits]),
            })
        } else if self.writes_indexed(inst, source, word, scalar) {
            bounds::Proof::default()
        } else {
            current
        }
    }

}
impl Builder<'_> {
    pub(super) fn application_condition_writes(&self, code: &[Inst], place: &Place, component: usize) -> bool {
        let (positions, index) = self.value_memory_location(place);
        let position = positions.get(component);
        let slot = position.and_then(|p| match p { Position::Local(slot) => Some(*slot), _ => None });
        let loads = ApplicationLoads(self);
        let scalar = place.ty().components[component].0;
        let context = ConditionWrite { loads: &loads, position, scalar, index };
        let query = WriteQuery::of(&context, WriteQueryKind::Condition, slot);
        let host = WriteHost { ir: dataflow::HOST, overlaps: condition_call_write };
        unsafe { source_block_writes(dataflow::Span::slice(code), query, host) != 0 }
    }
    pub(super) fn application_iteration_interference<'s>(&self, data: &DataReference, index: &Value, proof: &mut bounds::Proof, states: impl Iterator<Item=&'s flow::LoopState>+Clone, controls: &BTreeMap<Reg, Value>, writes: &effects::LoopWrites) {
        let loads = ApplicationLoads(self);
        let (offset, ty) = data.element_layout();
        for (component, &(scalar, word)) in ty.components.iter().enumerate() {
            let mut current = proof.project(&[component], ty.components.len());
            for state in states.clone() {
                if let Some(source) = loads.stored_position(&self.code, &data.data, index, offset + word, scalar, state, writes) {
                    let query = InterferenceQuery { builder: self, source, word: offset + word, scalar, state, controls };
                    if let Some(other) = query.walk(&self.code, &state.path) { current.join_condition(&other, 1, None); }
                } else { current = bounds::Proof::default(); }
            }
            proof.assign(&[component], ty.components.len(), current);
        }
    }
    pub(super) fn application_indexed_proof<'s>(&self, data: &Data, index: &Value, initial:&Value, states: impl Iterator<Item=&'s flow::LoopState>+Clone, controls: &BTreeMap<Reg, Value>, writes: &effects::LoopWrites) -> (bounds::Proof,bounds::Proof) {
        let loads = ApplicationLoads(self);
        let mut output = [bounds::Proof::default(),bounds::Proof::default()];
        let initial=bounds::Proof::capture(initial);
        for (component, &(scalar, word)) in data.ty.components.iter().enumerate() {
            let mut common: [Option<bounds::Proof>;2] = [None,None];
            for state in states.clone() {
                let paths=if let Some(source) = loads.stored_position(&self.code, data, index, word, scalar, state, writes) {
                    let query = StoredWriteQuery { builder: self, data, source, word, scalar, state, controls };
                    let paths = query.walk(&self.code, initial.project(&[component], data.ty.components.len()), &state.path);
                    [join_stored(paths.next, paths.continued, None), paths.broken]
                }else{[Some(bounds::Proof::default()),Some(bounds::Proof::default())]};
                for (part,proof) in paths.into_iter().enumerate(){if let Some(proof)=proof{
                    if let Some(value)=&mut common[part]{value.join_condition(&proof,1,None);}else{common[part]=Some(proof);}
                }}
            }
            for (part,proof) in common.into_iter().enumerate(){if let Some(proof)=proof{output[part].assign(&[component],data.ty.components.len(),proof);}}
        }
        let [normal,broken]=output;(normal,broken)
    }
    pub(super) fn application_read_snapshots(&self) -> impl FnMut(Reg) -> Reg + '_ {
        let loads = ApplicationLoads(self);
        let mut truths = SnapshotTruthContext { builder: self, branches: BTreeMap::new() };
        move |reg| {
            let host = SnapshotHost {
                registers: REGISTER_HOST, truth_context: ptr::from_mut(&mut truths).cast(), truth: snapshot_truth,
            };
            unsafe { source_read_snapshot(loads.register_source(), host, reg) }
        }
    }
}

#[derive(Default)]
#[repr(C)]
struct ApplicationByteOffset { low: u64, high: u64 }

impl From<u128> for ApplicationByteOffset {
    fn from(value: u128) -> Self { Self { low: value as u64, high: (value >> 64) as u64 } }
}

impl From<ApplicationByteOffset> for u128 {
    fn from(value: ApplicationByteOffset) -> Self { u128::from(value.low) | (u128::from(value.high) << 64) }
}

#[derive(Default)]
#[repr(C)]
struct ApplicationByteRange { start: ApplicationByteOffset, end: ApplicationByteOffset }

impl From<&std::ops::Range<u128>> for ApplicationByteRange {
    fn from(range: &std::ops::Range<u128>) -> Self {
        Self { start: range.start.into(), end: range.end.into() }
    }
}

fn application_byte_range(index: u64, stride: u64, word: u32, width: u32) -> std::ops::Range<u128> {
    let range = unsafe { source_byte_range(index, stride, word, width) };
    range.start.into()..range.end.into()
}

#[repr(C)]
struct OriginalAddress { low: Reg, high: Reg }

impl From<[Reg; 2]> for OriginalAddress {
    fn from([low, high]: [Reg; 2]) -> Self { Self { low, high } }
}

#[repr(C)]
struct DatasetFrameLayout {
    root: Reg,
    declared_stride: usize,
    parameter_stride: Reg,
    parameter_offset: Reg,
    parameter: u32,
    wide: u32,
}

impl DatasetFrameLayout {
    fn new(root: Reg, ty: &Ty, layout: &DataLayout, wide: bool) -> Self {
        let (parameter_stride, parameter_offset, parameter) = match layout {
            DataLayout::Declared => (0, 0, 0),
            DataLayout::Parameter { stride, offset, .. } => (stride.regs[0], offset.regs[0], 1),
        };
        Self {
            root, declared_stride: ir::align_up(ty.size, ty.align) as usize,
            parameter_stride, parameter_offset, parameter, wide: u32::from(wide),
        }
    }
}

#[repr(C)]
struct NestedFrameLoad { layout: DatasetFrameLayout, word: u32, scalar: u32 }

#[repr(C)]
struct FrameIndex {
    context: *const c_void,
    matches: unsafe extern "C" fn(*const c_void, Reg) -> u32,
}

type ResourceLocation = (effects::StorageWrite, Ty, DataLayout);

struct ActiveResourceEdge {
    parent: Box<view::Borrow>,
    fields: Vec<usize>,
    index: Option<bounds::Selector>,
}

struct ResourceStorageContext<'a, 'b, 'w, I> {
    loads: &'a ApplicationLoads<'b, 'w>,
    edges: I,
    edge: Option<ActiveResourceEdge>,
    parents: Option<std::vec::IntoIter<ResourceLocation>>,
    parent: Option<ResourceLocation>,
    element: Option<Ty>,
    output: Vec<ResourceLocation>,
}

type ResourceEdges = (view::Source, bounds::Clause);

impl<I: Iterator<Item = ResourceEdges>> ResourceStorageContext<'_, '_, '_, I> {
    fn host(&mut self) -> ResourceStorageHost {
        ResourceStorageHost {
            context: ptr::from_mut(self).cast(),
            edge: resource_storage_edge::<I>,
            parent: resource_storage_parent::<I>,
            field: resource_storage_field,
            element_type: resource_storage_element_type,
            load: resource_storage_load::<I>,
            index_matches: resource_storage_index_matches::<I>,
            emit: resource_storage_emit::<I>,
        }
    }
}

#[repr(u32)]
enum ResourceStorageNeed { Root, ResolveParent, ResolveElement, Complete, Unavailable }

#[repr(C)]
#[derive(Default)]
struct ResourceStorageCursor {
    request: *const crate::ast::TypeName,
    root: Reg,
    word: u32,
    indexed: u32,
    produced: u32,
    phase: u32,
}

#[repr(u32)]
enum ResourceEdgeKind { End, Inactive, Element, Other }

#[repr(u32)]
enum ResourceParentKind { Unavailable, End, Frame, Descendants }

#[repr(C)]
struct ResourceParent {
    ty: *const Ty,
    fields: dataflow::Span,
    root: Reg,
    kind: ResourceParentKind,
    indexed: u32,
}

#[repr(C)]
struct ResourceField { ty: *const Ty, word: u32 }

#[repr(C)]
struct ResourceStorageHost {
    context: *mut c_void,
    edge: unsafe extern "C" fn(*mut c_void) -> ResourceEdgeKind,
    parent: unsafe extern "C" fn(*mut c_void) -> ResourceParent,
    field: unsafe extern "C" fn(*const Ty, usize) -> ResourceField,
    element_type: unsafe extern "C" fn(*const Ty) -> *const crate::ast::TypeName,
    load: unsafe extern "C" fn(*const c_void, u32) -> NestedFrameLoad,
    index_matches: unsafe extern "C" fn(*const c_void, Reg) -> u32,
    emit: unsafe extern "C" fn(*mut c_void, Reg, u32),
}

unsafe extern "C" fn resource_storage_edge<I: Iterator<Item = ResourceEdges>>(context: *mut c_void) -> ResourceEdgeKind {
    let context = unsafe { &mut *context.cast::<ResourceStorageContext<'_, '_, '_, I>>() };
    match context.edges.next() {
        None => ResourceEdgeKind::End,
        Some((_, when)) if !when.possible() => ResourceEdgeKind::Inactive,
        Some((view::Source::Element { parent, fields, index }, _)) => {
            context.edge = Some(ActiveResourceEdge { parent, fields, index });
            ResourceEdgeKind::Element
        }
        Some(_) => ResourceEdgeKind::Other,
    }
}

unsafe extern "C" fn resource_storage_parent<I>(context: *mut c_void) -> ResourceParent {
    let context = unsafe { &mut *context.cast::<ResourceStorageContext<'_, '_, '_, I>>() };
    let next = context.parents.as_mut().and_then(Iterator::next);
    context.parent = next;
    let Some((location, ty, _)) = &context.parent else {
        let kind = if context.parents.is_some() { ResourceParentKind::End } else { ResourceParentKind::Unavailable };
        return ResourceParent { ty: ptr::null(), fields: dataflow::Span::EMPTY, root: 0, kind, indexed: 0 };
    };
    let kind = if location.kind == effects::StorageWriteKind::Descendants {
        ResourceParentKind::Descendants
    } else {
        ResourceParentKind::Frame
    };
    let edge = context.edge.as_ref().unwrap();
    ResourceParent {
        ty: ptr::from_ref(ty), fields: dataflow::Span::slice(&edge.fields),
        root: location.root, kind, indexed: u32::from(edge.index.is_some()),
    }
}

unsafe extern "C" fn resource_storage_field(ty: *const Ty, index: usize) -> ResourceField {
    let (word, field) = unsafe { &*ty }.aggregate_part(index);
    ResourceField { ty: ptr::from_ref(field), word }
}

unsafe extern "C" fn resource_storage_element_type(ty: *const Ty) -> *const crate::ast::TypeName {
    unsafe { &*ty }.dataset.as_deref().map_or(ptr::null(), ptr::from_ref)
}

unsafe extern "C" fn resource_storage_load<I>(context: *const c_void, word: u32) -> NestedFrameLoad {
    let context = unsafe { &*context.cast::<ResourceStorageContext<'_, '_, '_, I>>() };
    let (location, ty, layout) = context.parent.as_ref().unwrap();
    let root = location.root;
    let layout = DatasetFrameLayout::new(root, ty, layout, context.loads.0.registers[root] == Scalar::U64);
    NestedFrameLoad { layout, word, scalar: Scalar::U32 as u32 }
}

unsafe extern "C" fn resource_storage_index_matches<I>(context: *const c_void, at: Reg) -> u32 {
    let context = unsafe { &*context.cast::<ResourceStorageContext<'_, '_, '_, I>>() };
    let loads = context.loads;
    let actual = match loads.constant(at) {
        Some(value) => bounds::Operand::Constant(Scalar::U32, value),
        None => bounds::Operand::Value(ValueIdentity::Register(at)),
    };
    let actual = loads.0.element_index_operand(actual, (&loads.0.path, &loads.0.env));
    let index = context.edge.as_ref().unwrap().index.unwrap();
    u32::from(bounds::Selector::Direct(actual).equality(index, &loads.0.path) == Some(true))
}

unsafe extern "C" fn resource_storage_emit<I>(context: *mut c_void, root: Reg, descendants: u32) {
    let context = unsafe { &mut *context.cast::<ResourceStorageContext<'_, '_, '_, I>>() };
    let location = if descendants != 0 { effects::StorageWrite::descendants(root) }
        else { effects::StorageWrite::frame(root) };
    context.output.push((location, context.element.take().unwrap(), DataLayout::Declared));
    context.parent = None;
}

#[repr(u32)]
enum DatasetFramePlace { Value, Local, Other }

#[repr(C)]
struct StoredDatasetFrame {
    layout: DatasetFrameLayout,
    writes: LoopEffects,
    slots: dataflow::Span,
    place: DatasetFramePlace,
}

#[repr(C)]
struct IndexedByteAccess { source: dataflow::Node, word: u32, width: u32 }

#[repr(C)]
struct AddressWord { present: u32, value: usize }

impl AddressWord {
    fn from_option(value: Option<usize>) -> Self {
        Self { present: u32::from(value.is_some()), value: value.unwrap_or_default() }
    }

    fn option(self) -> Option<usize> { (self.present != 0).then_some(self.value) }
}

unsafe extern "C" {
    #[link_name = "bootstrap.application_snapshot::application_byte_range"]
    fn source_byte_range(index: u64, stride: u64, word: u32, width: u32) -> ApplicationByteRange;
    #[link_name = "bootstrap.application_snapshot::application_storage_includes_root"]
    fn source_storage_includes_root(source: SnapshotSource, host: RegisterHost, written: effects::StorageWrite, root: Reg) -> u32;
    #[link_name = "bootstrap.application_snapshot::application_storage_changes"]
    fn source_storage_changes(source: SnapshotSource, host: RegisterHost, effects: LoopEffects,
        root: AddressWord, range: ApplicationByteRange, has_range: u32) -> u32;
    #[link_name = "bootstrap.application_snapshot::application_store_overlap"]
    fn source_store_overlap(read: IndexedByteAccess, target: IndexedByteAccess, offset: dataflow::Span,
        source: SnapshotSource, host: RegisterHost) -> u32;
    #[link_name = "bootstrap.application_snapshot::application_frame_root"]
    fn source_frame_root(source: SnapshotSource, host: RegisterHost, address: OriginalAddress) -> AddressWord;
    #[link_name = "bootstrap.application_snapshot::application_allocated"]
    fn source_allocated(source: SnapshotSource, host: RegisterHost, root: Reg) -> u32;
    #[link_name = "bootstrap.application_snapshot::application_resource_storage_step"]
    fn source_resource_storage_step(cursor: *mut ResourceStorageCursor, source: SnapshotSource,
        host: RegisterHost, storage: ResourceStorageHost, root_matched: u32, unresolved: u32) -> ResourceStorageNeed;
    #[link_name = "bootstrap.application_snapshot::application_dataset_position"]
    fn source_dataset_position(source: SnapshotSource, host: RegisterHost, node: dataflow::Node, frame: StoredDatasetFrame, index: FrameIndex) -> u32;
    #[link_name = "bootstrap.application_snapshot::application_same_position"]
    fn source_same_position(source: SnapshotSource, host: RegisterHost, a: dataflow::Node, b: dataflow::Node,
        exact_index: u32) -> u32;
}

#[repr(u32)]
enum ApplicationCallEffect { Preserves, Writes, FunctionContract }

unsafe extern "C" {
    #[link_name = "bootstrap.application_snapshot::application_call_fallback"]
    fn source_call_fallback(call: dataflow::Node, ir: dataflow::Host) -> ApplicationCallEffect;
    #[link_name = "bootstrap.application_snapshot::application_call_writes_memory"]
    fn source_call_writes_memory(call: dataflow::Node, ir: dataflow::Host) -> u32;
}

#[repr(u32)]
enum WriteQueryKind { Local, Indexed, Condition }
#[repr(u32)]
enum WriteEffectKind { Call, Store, Reference }

#[repr(C)]
struct WriteQuery {
    context: *const c_void,
    slot: usize,
    kind: WriteQueryKind,
    has_slot: u32,
}

impl WriteQuery {
    fn of<T>(context: &T, kind: WriteQueryKind, slot: Option<usize>) -> Self {
        Self {
            context: ptr::from_ref(context).cast(),
            slot: slot.unwrap_or_default(),
            kind,
            has_slot: u32::from(slot.is_some()),
        }
    }
}

#[repr(C)]
struct WriteEffect {
    node: *const c_void,
    component: *const c_void,
    kind: WriteEffectKind,
}

#[repr(C)]
struct WriteHost {
    ir: dataflow::Host,
    overlaps: unsafe extern "C" fn(*const c_void, WriteEffect) -> u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.application_snapshot::application_instruction_writes"]
    fn source_instruction_writes(inst: *const c_void, query: WriteQuery, host: WriteHost) -> u32;
    #[link_name = "bootstrap.application_snapshot::application_block_writes"]
    fn source_block_writes(code: dataflow::Span, query: WriteQuery, host: WriteHost) -> u32;
}

struct LocalWrite<'a, 'builder, 'world> {
    loads: &'a ApplicationLoads<'builder, 'world>,
    slot: usize,
}

unsafe extern "C" fn local_call_write(context: *const c_void, effect: WriteEffect) -> u32 {
    let input = unsafe { &*context.cast::<LocalWrite<'_, '_, '_>>() };
    let call = unsafe { &*effect.node.cast::<Call>() };
    let location = Position::Local(input.slot);
    u32::from(input.loads.call_memory_writes(call, false, |borrow| {
        input.loads.0.address_write_positions(borrow).is_none_or(|positions| {
            positions.iter().any(|written| owned_presence::Presence::selected(written, &location)
                != owned_presence::Presence::None)
        })
    }))
}

struct ConditionWrite<'a, 'builder, 'world> {
    loads: &'a ApplicationLoads<'builder, 'world>,
    position: Option<&'a Position>,
    scalar: Scalar,
    index: Option<bounds::Operand>,
}

unsafe extern "C" fn condition_call_write(context: *const c_void, effect: WriteEffect) -> u32 {
    let input = unsafe { &*context.cast::<ConditionWrite<'_, '_, '_>>() };
    let call = unsafe { &*effect.node.cast::<Call>() };
    u32::from(input.loads.call_memory_writes(call, true, |borrow| {
        borrow.pending() || input.position.is_none_or(|position| {
            address::MemoryEffect::of(borrow, Access::InOut, None)
                .written_bytes(position, input.scalar, input.index) != 0
        })
    }))
}

struct IndexedWrite<'a, 'builder, 'world> {
    loads: &'a ApplicationLoads<'builder, 'world>,
    read: &'a IndexedSource,
    word: u32,
    scalar: Scalar,
}

impl IndexedWrite<'_, '_, '_> {
    fn store_overlaps(&self, source: &IndexedSource, offset: Option<Reg>, word: u32, scalar: Scalar) -> bool {
        self.loads.store_overlaps(self.read, self.word, self.scalar, source, offset, word, scalar)
    }

    fn call_overlaps(&self, call: &Call) -> bool {
        let loads = self.loads;
        let allocated = matches!(self.read, IndexedSource::View { address, .. }
            if loads.frame_root(*address).is_some_and(|root| loads.allocated(root)));
        loads.call_memory_writes(call, false, |borrow| {
            if let CallTarget::Defined(name) = &call.target
                && call.memory_use.is_some_and(|memory| loads.0.view_model.call_at_memory(memory, false).is_some())
                && loads.0.functions.writes_only_references(name) {
                return unsafe { source_call_writes_memory(dataflow::Node::call(call), dataflow::HOST) != 0 };
            }
            if borrow.pending() || address::external_memory(borrow) { return true; }
            borrow.sources.entries().any(|(source, when)| {
                when.possible() && !matches!(source, view::Source::Position(origin)
                    if allocated && matches!(origin.root, address::Root::Local { .. }))
            })
        })
    }
}

unsafe extern "C" fn indexed_write(context: *const c_void, effect: WriteEffect) -> u32 {
    let input = unsafe { &*context.cast::<IndexedWrite<'_, '_, '_>>() };
    let written = match effect.kind {
        WriteEffectKind::Call => input.call_overlaps(unsafe { &*effect.node.cast::<Call>() }),
        WriteEffectKind::Store => {
            let inst = unsafe { &*effect.node.cast::<Inst>() };
            match &inst.kind {
                InstKind::Store { binding, index, word, value } => input.store_overlaps(
                    &IndexedSource::Data { binding: *binding, index: *index }, None, *word,
                    input.loads.0.registers[*value],
                ),
                InstKind::StoreIndexed { source, offset, word, value } => input.store_overlaps(
                    source, Some(*offset), *word, input.loads.0.registers[*value],
                ),
                _ => unreachable!(),
            }
        }
        WriteEffectKind::Reference => {
            let reference = unsafe { &*effect.node.cast::<ir::CallReference>() };
            let &(scalar, word) = unsafe { &*effect.component.cast::<(Scalar, u32)>() };
            let ir::CallStorage::Indexed(source) = &reference.storage else { unreachable!() };
            input.store_overlaps(source, reference.offset, reference.word + word, scalar)
        }
    };
    u32::from(written)
}

struct SnapshotTruthContext<'a, 'w> {
    builder: &'a Builder<'w>,
    branches: BTreeMap<Reg, Option<bool>>,
}

#[repr(C)]
struct SnapshotSource {
    context: *const c_void,
    blocks: usize,
    instructions: usize,
    registers: dataflow::Span,
}

#[repr(C)]
struct LoopEffects {
    locals: *const effects::LoopSlots,
    storage: dataflow::Span,
    external: u32,
    unknown_storage: u32,
}

impl From<&effects::LoopWrites> for LoopEffects {
    fn from(writes: &effects::LoopWrites) -> Self {
        Self {
            locals: ptr::from_ref(&writes.locals),
            storage: dataflow::Span::slice(&writes.storage),
            external: u32::from(writes.external),
            unknown_storage: u32::from(writes.unknown_storage),
        }
    }
}

#[derive(Clone, Copy)]
#[repr(C)]
struct RegisterHost {
    ir: dataflow::Host,
    block: unsafe extern "C" fn(*const c_void, usize) -> dataflow::Span,
    writes_local: unsafe extern "C" fn(*const c_void, *const c_void, usize) -> u32,
    writes_load: unsafe extern "C" fn(*const c_void, *const c_void, *const c_void) -> u32,
    loop_effects: unsafe extern "C" fn(*const c_void, usize) -> LoopEffects,
}

const REGISTER_HOST: RegisterHost = RegisterHost {
    ir: dataflow::HOST, block: snapshot_block, writes_local: snapshot_writes_local,
    writes_load: snapshot_writes_load, loop_effects: snapshot_loop_effects,
};

#[repr(u32)]
enum SnapshotTruth { Unknown, Yes, No }

#[repr(C)]
struct SnapshotHost {
    registers: RegisterHost,
    truth_context: *mut c_void,
    truth: unsafe extern "C" fn(*mut c_void, Reg) -> SnapshotTruth,
}

unsafe extern "C" {
    #[link_name = "bootstrap.application_snapshot::application_register_constant"]
    fn source_register_constant(source: SnapshotSource, host: RegisterHost, register: Reg) -> AddressWord;
    #[link_name = "bootstrap.application_snapshot::application_register_equal"]
    fn source_register_equal(source: SnapshotSource, host: RegisterHost, left: Reg, right: Reg) -> u32;
    #[link_name = "bootstrap.application_snapshot::read_snapshot"]
    fn source_read_snapshot(source: SnapshotSource, host: SnapshotHost, register: Reg) -> Reg;
}

unsafe extern "C" fn snapshot_block(context: *const c_void, at: usize) -> dataflow::Span {
    let builder = unsafe { &*context.cast::<ApplicationLoads<'_, '_>>() }.0;
    let code = builder.loop_contexts.get(at).map_or(builder.code.as_slice(), |scope| scope.outer.as_slice());
    dataflow::Span::slice(code)
}

unsafe extern "C" fn snapshot_writes_local(context: *const c_void, inst: *const c_void, slot: usize) -> u32 {
    let loads = unsafe { &*context.cast::<ApplicationLoads<'_, '_>>() };
    u32::from(loads.writes_local(unsafe { &*inst.cast::<Inst>() }, slot))
}

unsafe extern "C" fn snapshot_writes_load(context: *const c_void, inst: *const c_void, load: *const c_void) -> u32 {
    let loads = unsafe { &*context.cast::<ApplicationLoads<'_, '_>>() };
    u32::from(loads.writes(unsafe { &*inst.cast::<Inst>() }, unsafe { &*load.cast::<Inst>() }))
}

// The borrowed locals and storage remain part of the original immutable loop summary.
unsafe extern "C" fn snapshot_loop_effects(context: *const c_void, at: usize) -> LoopEffects {
    let loads = unsafe { &*context.cast::<ApplicationLoads<'_, '_>>() };
    (&loads.0.loop_contexts[at].writes).into()
}

unsafe extern "C" fn snapshot_truth(context: *mut c_void, reg: Reg) -> SnapshotTruth {
    let context = unsafe { &mut *context.cast::<SnapshotTruthContext<'_, '_>>() };
    let builder = context.builder;
    match *context.branches.entry(reg).or_insert_with(|| {
        let value = Value {
            ty: Ty::scalar(Scalar::Bool), regs: vec![reg], proof: bounds::Proof::default(),
            literal: false, uniform: false, constant: None,
        };
        builder.condition_truth(&bounds::Condition::of(&value), None)
    }) {
        Some(true) => SnapshotTruth::Yes,
        Some(false) => SnapshotTruth::No,
        None => SnapshotTruth::Unknown,
    }
}

struct StoredPositionQuery<'a, 'w> {
    builder: &'a Builder<'w>,
    data: &'a Data,
    index: &'a Value,
    state: &'a flow::LoopState,
    writes: &'a effects::LoopWrites,
}

#[repr(C)]
struct StoredPositionHost {
    ir: dataflow::Host,
    zero_offset: unsafe extern "C" fn(*const c_void, Reg) -> u32,
    matches_position: unsafe extern "C" fn(*const c_void, *const IndexedSource) -> u32,
}

const STORED_POSITION_HOST: StoredPositionHost = StoredPositionHost {
    ir: dataflow::HOST, zero_offset: stored_zero_offset, matches_position: stored_matches_position,
};

unsafe extern "C" {
    #[link_name = "bootstrap.ir_control::stored_position"]
    fn source_stored_position(
        code: dataflow::Span, registers: dataflow::Span, word: u32, scalar: u32,
        context: *const c_void, host: StoredPositionHost,
    ) -> *const IndexedSource;
}

unsafe extern "C" fn stored_zero_offset(context: *const c_void, reg: Reg) -> u32 {
    let query = unsafe { &*context.cast::<StoredPositionQuery<'_, '_>>() };
    u32::from(ApplicationLoads(query.builder).constant(reg) == Some(0))
}

unsafe extern "C" fn stored_matches_position(context: *const c_void, source: *const IndexedSource) -> u32 {
    let query = unsafe { &*context.cast::<StoredPositionQuery<'_, '_>>() };
    let source = unsafe { &*source };
    let data = query.data;
    let (place, slots) = match data.place.as_ref().map(Place::storage) {
        None => (DatasetFramePlace::Value, dataflow::Span::EMPTY),
        Some(Place::Local(_, slots, _)) => (DatasetFramePlace::Local, dataflow::Span::slice(slots)),
        Some(_) => (DatasetFramePlace::Other, dataflow::Span::EMPTY),
    };
    let layout = DatasetFrameLayout::new(data.root.regs[0], &data.ty, &data.layout, data.root.ty == Ty::scalar(Scalar::U64));
    let frame = StoredDatasetFrame { layout, writes: query.writes.into(), slots, place };
    let index = FrameIndex { context, matches: stored_dataset_index_matches };
    unsafe { source_dataset_position(ApplicationLoads(query.builder).register_source(), REGISTER_HOST,
        dataflow::Node::indexed(source), frame, index) }
}

unsafe extern "C" fn stored_dataset_index_matches(context: *const c_void, reg: Reg) -> u32 {
    let query = unsafe { &*context.cast::<StoredPositionQuery<'_, '_>>() };
    u32::from(ApplicationLoads(query.builder).index_equal(reg, query.index, &query.state.path, &query.state.env))
}

#[derive(Default)]
struct StoredWritePaths {
    next: Option<bounds::Proof>,
    continued: Option<bounds::Proof>,
    exited: Option<bounds::Proof>,
    broken: Option<bounds::Proof>,
}

fn join_stored(
    a: Option<bounds::Proof>, b: Option<bounds::Proof>, choice: Option<&bounds::Condition>,
) -> Option<bounds::Proof> {
    match (a, b) {
        (Some(mut a), Some(b)) => {
            a.join_condition(&b, 1, choice);
            Some(a)
        }
        (a, None) | (None, a) => a,
    }
}

struct StoredWriteQuery<'a, 'w> {
    builder: &'a Builder<'w>,
    data: &'a Data,
    source: &'a IndexedSource,
    word: u32,
    scalar: Scalar,
    state: &'a flow::LoopState,
    controls: &'a BTreeMap<Reg, Value>,
}

struct StoredWriteRun<'a, 'input, 'w> {
    query: &'a StoredWriteQuery<'input, 'w>,
    code: &'a [Inst],
    path: &'a bounds::Clause,
    paths: StoredWritePaths,
}

impl StoredWriteQuery<'_, '_> {
    fn walk(&self, code: &[Inst], initial: bounds::Proof, path: &bounds::Clause) -> StoredWritePaths {
        let mut run = StoredWriteRun { query: self, code, path, paths: StoredWritePaths {
            next: Some(initial), ..StoredWritePaths::default()
        }};
        unsafe { source_stored_write_paths(dataflow::Span::slice(code), ptr::from_mut(&mut run).cast(), STORED_WRITE_HOST); }
        run.paths
    }
}

#[repr(u32)]
#[allow(dead_code)] // These instruction routes are supplied by B.
enum StoredTransfer { Continue, Exit, Break }

#[repr(u32)]
enum StoredTruth { Both, Yes, No }

fn stored_branch(
    controls: &BTreeMap<Reg, Value>, reg: Reg, path: &bounds::Clause,
) -> (bounds::Condition, StoredTruth) {
    let condition = controls.get(&reg).map_or_else(
        || bounds::Condition::of(&Value {
            ty: Ty::scalar(Scalar::Bool), regs: vec![reg], proof: bounds::Proof::default(),
            literal: false, uniform: false, constant: None,
        }),
        bounds::Condition::of,
    );
    let truth = match condition.truth_in(path) {
        None => StoredTruth::Both,
        Some(true) => StoredTruth::Yes,
        Some(false) => StoredTruth::No,
    };
    (condition, truth)
}

#[repr(C)]
struct StoredWriteHost {
    ir: dataflow::Host,
    active: unsafe extern "C" fn(*mut c_void) -> u32,
    transfer: unsafe extern "C" fn(*mut c_void, StoredTransfer),
    branch: unsafe extern "C" fn(*mut c_void, Reg, dataflow::Span, dataflow::Span),
    scope: unsafe extern "C" fn(*mut c_void, dataflow::Span),
    write: unsafe extern "C" fn(*mut c_void, usize),
}

const STORED_WRITE_HOST: StoredWriteHost = StoredWriteHost {
    ir: dataflow::HOST, active: stored_write_active, transfer: stored_write_transfer,
    branch: stored_write_branch, scope: stored_write_scope, write: stored_write_instruction,
};

unsafe extern "C" {
    #[link_name = "bootstrap.ir_control::stored_write_paths"]
    fn source_stored_write_paths(code: dataflow::Span, context: *mut c_void, host: StoredWriteHost);
    #[link_name = "bootstrap.ir_control::stored_arms"]
    fn source_stored_arms(
        context: *mut c_void, truth: StoredTruth, arm: unsafe extern "C" fn(*mut c_void, u32, u32),
    );
}

unsafe extern "C" fn stored_write_active(context: *mut c_void) -> u32 {
    let run = unsafe { &*context.cast::<StoredWriteRun<'_, '_, '_>>() };
    u32::from(run.paths.next.is_some())
}

unsafe extern "C" fn stored_write_transfer(context: *mut c_void, transfer: StoredTransfer) {
    let run = unsafe { &mut *context.cast::<StoredWriteRun<'_, '_, '_>>() };
    let next = run.paths.next.take();
    let target = match transfer {
        StoredTransfer::Continue => &mut run.paths.continued,
        StoredTransfer::Exit => &mut run.paths.exited,
        StoredTransfer::Break => &mut run.paths.broken,
    };
    *target = join_stored(target.take(), next, None);
}

struct StoredWriteBranch<'a, 'input, 'w> {
    query: &'a StoredWriteQuery<'input, 'w>,
    path: &'a bounds::Clause,
    code: [&'a [Inst]; 2],
    condition: bounds::Condition,
    input: Option<bounds::Proof>,
    arms: [StoredWritePaths; 2],
}

unsafe extern "C" fn stored_write_arm(context: *mut c_void, yes: u32, copy: u32) {
    let branch = unsafe { &mut *context.cast::<StoredWriteBranch<'_, '_, '_>>() };
    let input = if copy != 0 { branch.input.as_ref().unwrap().clone() } else { branch.input.take().unwrap() };
    let arm = yes as usize;
    let path = branch.condition.assume(branch.path, yes != 0);
    branch.arms[arm] = branch.query.walk(branch.code[arm], input, &path);
}

unsafe extern "C" fn stored_write_branch(context: *mut c_void, reg: Reg, yes: dataflow::Span, no: dataflow::Span) {
    let run = unsafe { &mut *context.cast::<StoredWriteRun<'_, '_, '_>>() };
    let (condition, truth) = stored_branch(run.query.controls, reg, run.path);
    let mut branch = StoredWriteBranch {
        query: run.query, path: run.path, code: unsafe { [no.as_slice(), yes.as_slice()] },
        condition, input: run.paths.next.take(), arms: [StoredWritePaths::default(), StoredWritePaths::default()],
    };
    unsafe { source_stored_arms(ptr::from_mut(&mut branch).cast(), truth, stored_write_arm); }
    let [no, yes] = branch.arms;
    let choice = Some(&branch.condition);
    run.paths.next = join_stored(yes.next, no.next, choice);
    run.paths.continued = join_stored(run.paths.continued.take(), join_stored(yes.continued, no.continued, choice), None);
    run.paths.exited = join_stored(run.paths.exited.take(), join_stored(yes.exited, no.exited, choice), None);
    run.paths.broken = join_stored(run.paths.broken.take(), join_stored(yes.broken, no.broken, choice), None);
}

unsafe extern "C" fn stored_write_scope(context: *mut c_void, body: dataflow::Span) {
    let run = unsafe { &mut *context.cast::<StoredWriteRun<'_, '_, '_>>() };
    let child = run.query.walk(unsafe { body.as_slice() }, run.paths.next.take().unwrap(), run.path);
    run.paths.next = join_stored(child.next, child.exited, None);
    run.paths.continued = join_stored(run.paths.continued.take(), child.continued, None);
    run.paths.broken = join_stored(run.paths.broken.take(), child.broken, None);
}

unsafe extern "C" fn stored_write_instruction(context: *mut c_void, index: usize) {
    let run = unsafe { &mut *context.cast::<StoredWriteRun<'_, '_, '_>>() };
    let query = run.query;
    run.paths.next = Some(ApplicationLoads(query.builder).stored_write(
        &run.code[index], run.paths.next.take().unwrap(), query.data, query.source,
        query.word, query.scalar, run.path, query.state,
    ));
}

struct InterferenceQuery<'a, 'w> {
    builder: &'a Builder<'w>,
    source: &'a IndexedSource,
    word: u32,
    scalar: Scalar,
    state: &'a flow::LoopState,
    controls: &'a BTreeMap<Reg, Value>,
}

struct InterferenceRun<'a, 'input, 'w> {
    query: &'a InterferenceQuery<'input, 'w>,
    code: &'a [Inst],
    path: &'a bounds::Clause,
    result: Option<bounds::Proof>,
}

impl InterferenceQuery<'_, '_> {
    fn walk(&self, code: &[Inst], path: &bounds::Clause) -> Option<bounds::Proof> {
        let mut run = InterferenceRun { query: self, code, path, result: None };
        unsafe { source_iteration_interference(dataflow::Span::slice(code), ptr::from_mut(&mut run).cast(), INTERFERENCE_HOST); }
        run.result
    }

    fn write(&self, inst: &Inst, path: &bounds::Clause) -> Option<bounds::Proof> {
        let loads = ApplicationLoads(self.builder);
        let (source, word, scalar) = (self.source, self.word, self.scalar);
        if matches!(&inst.kind, InstKind::Call(call) if loads.current_reference_writes(call, source, word, scalar))
            || loads.field_store(source, word, scalar, inst, true).is_some()
            || !loads.writes_indexed(inst, source, word, scalar)
        {
            return None;
        }
        // An overlapping store to another index can affect an earlier iteration.
        // Its scalar value is another possible final value, regardless of order.
        Some(match loads.field_store(source, word, scalar, inst, false) {
            Some(value) => bounds::scoped_proof(
                &Ty::scalar(scalar), bounds::Proof::default().with_identity(ValueIdentity::Register(value)), path, &self.state.env,
            ),
            None => bounds::Proof::default(),
        })
    }
}

#[repr(C)]
struct InterferenceHost {
    ir: dataflow::Host,
    branch: unsafe extern "C" fn(*mut c_void, Reg, dataflow::Span, dataflow::Span),
    nested: unsafe extern "C" fn(*mut c_void, dataflow::Span, dataflow::Span),
    write: unsafe extern "C" fn(*mut c_void, usize),
}

const INTERFERENCE_HOST: InterferenceHost = InterferenceHost {
    ir: dataflow::HOST, branch: interference_branch, nested: interference_nested, write: interference_write,
};

unsafe extern "C" {
    #[link_name = "bootstrap.ir_control::iteration_interference"]
    fn source_iteration_interference(code: dataflow::Span, context: *mut c_void, host: InterferenceHost);
}

struct InterferenceBranch<'a, 'input, 'w> {
    query: &'a InterferenceQuery<'input, 'w>,
    path: &'a bounds::Clause,
    code: [&'a [Inst]; 2],
    condition: bounds::Condition,
    result: Option<bounds::Proof>,
}

unsafe extern "C" fn interference_arm(context: *mut c_void, yes: u32, _: u32) {
    let branch = unsafe { &mut *context.cast::<InterferenceBranch<'_, '_, '_>>() };
    let path = branch.condition.assume(branch.path, yes != 0);
    let result = branch.query.walk(branch.code[yes as usize], &path);
    branch.result = join_stored(branch.result.take(), result, None);
}

unsafe extern "C" fn interference_branch(context: *mut c_void, reg: Reg, yes: dataflow::Span, no: dataflow::Span) {
    let run = unsafe { &mut *context.cast::<InterferenceRun<'_, '_, '_>>() };
    let (condition, truth) = stored_branch(run.query.controls, reg, run.path);
    let mut branch = InterferenceBranch {
        query: run.query, path: run.path, code: unsafe { [no.as_slice(), yes.as_slice()] }, condition, result: None,
    };
    unsafe { source_stored_arms(ptr::from_mut(&mut branch).cast(), truth, interference_arm); }
    run.result = join_stored(run.result.take(), branch.result, None);
}

unsafe extern "C" fn interference_nested(context: *mut c_void, first: dataflow::Span, second: dataflow::Span) {
    let run = unsafe { &mut *context.cast::<InterferenceRun<'_, '_, '_>>() };
    let first = run.query.walk(unsafe { first.as_slice() }, run.path);
    // A scope has only the first span. A loop contributes its condition and body as one group.
    let second = (second.count != 0).then(|| run.query.walk(unsafe { second.as_slice() }, run.path)).flatten();
    run.result = join_stored(run.result.take(), join_stored(first, second, None), None);
}

unsafe extern "C" fn interference_write(context: *mut c_void, index: usize) {
    let run = unsafe { &mut *context.cast::<InterferenceRun<'_, '_, '_>>() };
    let proof = run.query.write(&run.code[index], run.path);
    run.result = join_stored(run.result.take(), proof, None);
}

pub(super) fn pointer_type() -> Ty {
    let mut ty = Ty::vector(Scalar::U32, 2);
    ty.name = "__blink_frame".into();
    ty
}
pub(super) fn argument(value: Value) -> CallArgument {
    CallArgument::Value { #[cfg(feature = "compiler")] origin: None,
        dataset_borrow:None, ty: value.ty,
        values: value.regs,
    }
}
pub(super) fn runtime_call(
    name: &str,
    arguments: Vec<CallArgument>,
    result: Option<Ty>,
    values: Vec<Reg>,
    error: Option<Reg>,
    failure: Option<FailureContinuation>,
) -> Inst {
    Inst::new(InstKind::Call(Call {
        failure,
        error,
        target: CallTarget::External(ExternalName {
            library: crate::application::RUNTIME_LIBRARY.into(),
            symbol: format!("blink_{name}"),
        }),
        arguments,
        memory: Vec::new(),
        memory_use: None,
        result,
        values,
    }))
}
pub(crate) async fn compile_application(
    world: &World,
    instance: &crate::generics::Instance,
) -> Result<crate::application::Application> {
    let d = &instance.definition;
    let result_name=unsafe { world.call(instance.bindings.type_name(world,&d.function.result(),
        (&d.source,&d.module,&d.imports),d.function.span())).await }?;
    let result = if result_name.name == "void" || result_name.is_never() {
        None
    } else {
        Some(unsafe { world.call(world.ty(
            &result_name,
            &d.source,
            d.function.span(),
            &d.module,
            &d.imports,
        )).await }?)
    };
    if d.function.kind() != FunctionKind::Value
        || d.function.external().is_some()
        || d.function.target() != Target::Cpu
        || !d.function.params().is_empty()
        || !result.is_some_and(|result| {
            [Ty::scalar(Scalar::U32), Ty::scalar(Scalar::I32)].contains(&result)
        })
    {
        return d.source.fail(
            d.function.span(),
            "B262",
            "应用入口需要无参数的 u32／i32 普通函数，显式 on cpu；返回值是进程退出码",
        );
    }
    let context = Program {
        name: instance.name.clone(),
        source_origin: d.source_origin(),
        generated_origin: None,
        target: Target::Cpu,
        buffers: Vec::new(),
        accelerations: Vec::new(),
        textures: Vec::new(),
        uniforms: Vec::new(),
        uniform_bytes: 0,
        native_frame: None,
        resources: None,
        source_stages: 0,
        stages: Vec::new(),
        functions: std::sync::Arc::from([]),
        prefix_requirements: Vec::new(),
        prefix_guarantees: Vec::new(), element_requirements: Vec::new(), element_guarantees: Vec::new(), length_requirements: Vec::new(), imports: BTreeMap::new(),
    };
    let mut builder = unsafe { world.call(Builder::new(world, instance, &context, 0, Some(&instance.name))).await }?;
    let entry_anchor = GenerationAnchor::Definition {
        origin: d.source_origin().map(Arc::new), instance: Arc::from(instance.name.as_str()),
    };
    builder.application = Some(Context::default());
    builder.in_function = true;
    let result = unsafe { builder.world.call(builder.native_function(instance.clone(), Vec::new(), d.function.span(), Some(Arc::new(GeneratedOrigin {
        reason: GenerationReason::ApplicationEntryCall, trigger: Some(entry_anchor.clone()),
    })), None, None)).await }?;
    let result = builder.ordinary_return(result, d.function.span())?.unwrap();
    let app = builder.application.take().unwrap();
    let mut body = ValueCode {
        entry_origin: None,
        generated_origin: Some(Arc::new(GeneratedOrigin { reason: GenerationReason::ApplicationEntry, trigger: Some(entry_anchor.clone()) })),
        registers: builder.registers,
        locals: builder.locals,
        code: builder.code,
        inputs: Vec::new(),
        outputs: result.regs,
    };
    let finalized = unsafe { world.call(native_function::finish(world, builder.functions, &mut body, &builder.view_model)).await }?;
    let mut functions = finalized.functions;
    let imports = finalized.imports;
    let resources = live_resources(&mut body, &mut functions, app.frame, finalized.resources, &entry_anchor);
    crate::optimize::value_code(&mut body);
    Ok(crate::application::Application {
        compiler: world.worker.compiler().clone(),
        name: instance.name.clone(),
        body,
        functions,
        imports,
        resources,
    })
}

#[repr(u32)]
#[derive(Clone, Copy)]
#[allow(dead_code)] // Returned by bootstrap.ir_dataflow.
enum ApplicationResourceKind { Allocate = 0, Run = 1, Complete = 2, TaskStart = 3, Other = 4 }

#[repr(C)]
struct ApplicationResourceSlot { kind: ApplicationResourceKind, index: usize }

unsafe extern "C" {
    #[link_name = "bootstrap.ir_sdk_resources::application_resource_slot"]
    fn application_resource_slot(library: dataflow::Span, symbol: dataflow::Span) -> ApplicationResourceSlot;
}

fn resource_calls(code: &mut [Inst], visitor: &mut impl FnMut(&mut ExternalName, ApplicationResourceSlot)) {
    for instruction in code {
        match &mut (instruction).kind {
            InstKind::Call(call) => {
                if let CallTarget::External(name) = &mut call.target {
                    let resource = unsafe {
                        application_resource_slot(
                            dataflow::Span::slice(name.library.as_bytes()),
                            dataflow::Span::slice(name.symbol.as_bytes()),
                        )
                    };
                    visitor(name, resource);
                }
            }
            InstKind::Scope(body) | InstKind::Cleanup { body, .. } => resource_calls(body, visitor),
            InstKind::If { yes, no, .. } => {
                resource_calls(yes, visitor);
                resource_calls(no, visitor);
            }
            InstKind::Loop {
                condition, body, ..
            } => {
                resource_calls(condition, visitor);
                resource_calls(body, visitor);
            }
            _ => {}
        }
    }
}
fn visit_stage_bodies(
    stages: &mut [Stage],
    mut visit: impl FnMut(&mut Vec<Scalar>, &mut BTreeMap<usize, Ty>, &mut Vec<Inst>),
) {
    for stage in stages {
        visit(&mut stage.registers, &mut stage.locals, &mut stage.code);
        let values = match &mut stage.operation {
            Operation::CustomReduce(values) => values,
            Operation::CustomScan(scan) => &mut scan.values,
            Operation::CustomSegmentedReduce(reduction) => &mut reduction.values,
            _ => continue,
        };
        for body in values.project.iter_mut().chain([&mut values.identity, &mut values.combine]) {
            visit(&mut body.registers, &mut body.locals, &mut body.code);
        }
    }
}

fn declarations(
    codes: &mut [&mut Vec<Inst>],
    mut resources: crate::application::Resources,
) -> crate::application::Resources {
    use ApplicationResourceKind::{Allocate, Complete, Other, Run, TaskStart};

    let mut slots = [
        vec![None; resources.types.len()],
        vec![None; resources.programs.len()],
        vec![None; resources.completions.len()],
    ];
    let mut pending = Vec::new();
    let mut task_starts = false;
    let mut collect = |code: &mut [Inst], pending: &mut Vec<usize>| {
        resource_calls(code, &mut |_, resource| match resource.kind {
            Allocate | Run | Complete => {
                if let Some(position) = slots[resource.kind as usize].get_mut(resource.index)
                    && position.replace(resource.index).is_none()
                    && matches!(resource.kind, Run)
                {
                    pending.push(resource.index);
                }
            }
            TaskStart => task_starts = true,
            Other => {}
        });
    };
    for code in codes.iter_mut() {
        collect(code, &mut pending);
    }
    while let Some(index) = pending.pop() {
        visit_stage_bodies(&mut resources.programs[index].1.stages, |_, _, code| {
            collect(code, &mut pending);
        });
    }

    let [types, programs, completions] = &mut slots;
    let moved_types = compact_resources(&mut resources.types, types);
    let moved_programs = compact_resources(&mut resources.programs, programs);
    let moved_completions = compact_resources(&mut resources.completions, completions);
    if moved_types || moved_programs || moved_completions {
        let rewrite = |code: &mut [Inst]| {
            resource_calls(code, &mut |call, resource| {
                let prefix = match resource.kind {
                    Allocate => "allocate",
                    Run => "run",
                    Complete => "complete",
                    Other | TaskStart => return,
                };
                if let Some(index) = slots[resource.kind as usize].get(resource.index).copied().flatten()
                    && index != resource.index
                {
                    call.symbol = format!("blink_{prefix}_{index}");
                }
            });
        };
        for code in codes.iter_mut() {
            rewrite(code);
        }
        for (_, program) in &mut resources.programs {
            visit_stage_bodies(&mut program.stages, |_, _, code| rewrite(code));
        }
    }
    resources.task_starts = task_starts;
    resources
}

fn compact_resources<T>(resources: &mut Vec<T>, positions: &mut [Option<usize>]) -> bool {
    let mut input = 0;
    let mut output = 0;
    let mut moved = false;
    resources.retain(|_| {
        let old = input;
        input += 1;
        if positions[old].is_none() {
            return false;
        }
        positions[old] = Some(output);
        moved |= old != output;
        output += 1;
        true
    });
    moved
}
pub(super) fn module_resources(
    functions: &mut [FunctionBody],
    resources: crate::application::Resources,
) -> Option<crate::application::Resources> {
    let mut codes = functions
        .iter_mut()
        .map(|function| &mut function.body.code)
        .collect::<Vec<_>>();
    let resources = declarations(&mut codes, resources);
    (!resources.types.is_empty()
        || !resources.programs.is_empty()
        || !resources.completions.is_empty()
        || resources.task_starts)
        .then_some(resources)
}
fn live_resources(
    body: &mut ValueCode,
    functions: &mut [FunctionBody],
    frame: Option<Vec<Reg>>,
    resources: crate::application::Resources,
    entry_anchor: &GenerationAnchor,
) -> Option<crate::application::Resources> {
    let frame = frame?;
    if !dataflow::parallel_frame_used(&body.code, &frame) {
        return None;
    }
    let mut codes = std::iter::once(&mut body.code)
        .chain(functions.iter_mut().map(|function| &mut function.body.code))
        .collect::<Vec<_>>();
    let resources = declarations(&mut codes, resources);
    let base = body.registers.len();
    body.registers.extend([Scalar::U64, Scalar::U64, Scalar::U32, Scalar::U32, Scalar::Bool]);
    let [receiver, context, address, zero, ready] = [base, base + 1, base + 2, base + 3, base + 4];
    let origin = |reason| Arc::new(GeneratedOrigin { reason, trigger: Some(entry_anchor.clone()) });
    let generated = |kind, reason| Inst::generated(kind, origin(reason));
    let readiness = origin(GenerationReason::FrameReadiness);
    fn root_failure(code: &mut [Inst], frame: &[Reg]) {
        for inst in code {
            if let InstKind::Raise(error)=&inst.kind {
                inst.kind=runtime_call("application_failed",vec![
                    CallArgument::Value{origin:None,dataset_borrow:None,ty:pointer_type(),values:frame.to_vec()},
                    CallArgument::Value{origin:None,dataset_borrow:None,ty:Ty::scalar(Scalar::U64),values:vec![*error]},
                ],None,Vec::new(),None,None).kind;
            } else {match &mut inst.kind {
                InstKind::Scope(body)=>root_failure(body,frame),
                InstKind::If{yes,no,..}=>{root_failure(yes,frame);root_failure(no,frame);}
                InstKind::Loop{condition,body,..}=>{root_failure(condition,frame);root_failure(body,frame);}
                _=>{}
            }}
        }
    }
    let mut code = std::mem::take(&mut body.code);
    root_failure(&mut code,&frame);
    code.push(generated(runtime_call(
        "destroy",
        vec![CallArgument::Value { #[cfg(feature = "compiler")] origin: None, dataset_borrow:None, ty: pointer_type(), values: frame.clone() }],
        None,
        Vec::new(),
        None,
        None,
    ).kind, GenerationReason::FrameDestroy));
    body.code = vec![
        generated(InstKind::FunctionAddress(receiver, CallTarget::External(ExternalName {
            library: crate::application::RUNTIME_LIBRARY.into(),
            symbol: "blink_application_error".into(),
        })), GenerationReason::FrameErrorReceiver),
        generated(InstKind::Constant(context, Scalar::U64, 0), GenerationReason::FrameErrorContext),
        generated(runtime_call(
            "create",
            vec![
                CallArgument::Value { #[cfg(feature = "compiler")] origin: None, dataset_borrow:None, ty: Ty::scalar(Scalar::U64), values: vec![receiver] },
                CallArgument::Value { #[cfg(feature = "compiler")] origin: None, dataset_borrow:None, ty: Ty::scalar(Scalar::U64), values: vec![context] },
            ],
            Some(pointer_type()),
            frame.clone(),
            None,
            None,
        ).kind, GenerationReason::FrameCreate),
        Inst::generated(InstKind::Binary { dst: address, op: BinaryOp::Or, a: frame[0], b: frame[1] }, readiness.clone()),
        Inst::generated(InstKind::Constant(zero, Scalar::U32, 0), readiness.clone()),
        Inst::generated(InstKind::Binary { dst: ready, op: BinaryOp::Compare(Comparison::NotEqual), a: address, b: zero }, readiness.clone()),
        Inst::generated(InstKind::If {
            condition: ready,
            yes: code,
            no: vec![generated(InstKind::Constant(body.outputs[0], body.registers[body.outputs[0]], 1), GenerationReason::FrameFailureExit)],
        }, readiness),
    ];
    Some(resources)
}
impl Builder<'_> {
    // 独立检查 CPU 函数时，参数提供符号身份和真实接口形状；不创建物理存储。
    // Invocation read/write/inout/atomic交接原实际地址及布局，Host借用与拥有值沿原Frame句柄。
    pub(super) async fn application_parameter(
        &mut self,
        binding: usize,
        parameter: usize,
        access: Access,
        scalar: Scalar,
    ) -> Result<Data> {
        let input = function_inputs::application_parameter_input(self, scalar, access)?;
        let mut handle = self.application_root(input.root);
        handle.proof.set_view_borrow(0,view::Borrow::source(view::Source::Data(ValueIdentity::ResourceParameter(parameter,0))));
        let count = self.program.buffers[binding].count;
        let mut length = Value {
            ty: Ty::scalar(Scalar::U32),
            regs: vec![input.length],
            proof: count
                .map(|n| bounds::Proof::unsigned(n, n))
                .unwrap_or_default(),
            literal: false,
            uniform: false,
            constant: count.map(|n| vec![Bits::from(n)]),
        };
        length.proof = bounds::Proof::capture(&length).with_domains(Domains::from([
            IndexDomain::ApplicationLength(handle.identity()),
        ]));
        let initialization = (input.output != 0).then_some(Position::Parameter(input.scope, 0));
        let element_ty=self.program.buffers[binding].ty.clone();
        let mut model = unsafe { self.world.call(self.unknown_element_model(&element_ty, (&residency::Residency::parameter(parameter), &[]))).await }?;
        if input.output != 0 {
            model.restrict_owned(&owned_presence::Presence::None);
        }
        let elements = ElementFacts::Known(model);
        Ok(Box::new(DataPayload {
            prefixes: prefix::Fields::default(),
            elements,
            root: handle,
            place: None,
            initialization,
            ty: element_ty,
            length,
            count,
            ownership: if input.owned != 0 { Ownership::Owned } else { Ownership::Borrowed },
            access: input.access,
            residency: residency::Residency::parameter(parameter),
            layout: DataLayout::Declared,
        }))
    }
    pub(super) fn application_iteration_outputs(
        &self,
        begin: &Value,
        limit: &Value,
        selected: Option<&Data>,
    ) -> Vec<(Data, Vec<u32>)> {
        let domains = limit.proof.domains(0);
        self.env.values().flat_map(Binding::application_resources).chain(selected).filter_map(|data| {
            let scope = data.initialization.as_ref()?;
            if !(domains.contains(&IndexDomain::ApplicationLength(data.root.identity()))
                || limit.identity() == data.length.identity()
                || limit.minimum() == limit.maximum() && limit.minimum() == data.length.minimum() && limit.maximum() == data.length.maximum()) { return None; }
            let words = data.ty.components.iter().filter_map(|(_, offset)| {
                let word = *offset;
                let prefix = begin.minimum();
                (self.application_field_initialized(data, word) || begin.maximum() == prefix &&
                    scope.application_prefix_initialized(prefix,word,&self.initialized)).then_some(word)
            }).collect();
            Some((data.clone(), words))
        }).collect()
    }
    pub(super) fn application_iteration_prefix(
        &self,
        outputs: &[(Data, Vec<u32>)],
        index: ownership::ApplicationIndex,
    ) -> Vec<(Data, Vec<u32>)> {
        outputs
            .iter()
            .map(|(data, words)| {
                (
                    data.clone(),
                    words
                        .iter()
                        .copied()
                        .filter(|word| {
                            data.initialization.as_ref().unwrap()
                                .application_word_initialized(Some(index), *word, &self.initialized)
                        })
                        .collect(),
                )
            })
            .collect()
    }
    pub(super) fn initialize_application_words(&mut self, data: &Data, words: &[u32]) {
        let scope = data.initialization.as_ref().unwrap();
        self.initialized.extend(
            words
                .iter()
                .map(|word| scope.application_word(None,*word)),
        );
    }
    pub(super) fn application_empty_initialization(
        &self,
        mut initialized: BTreeSet<Position>,
    ) -> BTreeSet<Position> {
        for data in self.env.values().flat_map(Binding::application_resources) {
            if let Some(scope)=&data.initialization && data.length.maximum()==0 {
                initialized.extend(data.ty.components.iter().map(|(_,offset)|scope.application_word(None,*offset)));
            }
        }
        initialized
    }
    pub(super) fn application_initialization_state(&self) -> BTreeSet<Position> {
        self.application_empty_initialization(self.initialized.clone())
    }
    pub(super) fn take_application_initialization_state(&mut self) -> BTreeSet<Position> {
        let initialized = std::mem::take(&mut self.initialized);
        self.application_empty_initialization(initialized)
    }
    fn initialize_application_domain(
        &mut self,
        interface: &crate::check::compiled_contract::domain::Interface,
        data: &[DataReference],
    ) {
        #[repr(C)]
        struct TargetPosition {
            scope: *const Position,
            offset: u32,
        }

        #[repr(C)]
        struct Host {
            context: *mut c_void,
            target: unsafe extern "C" fn(*const c_void, usize) -> TargetPosition,
            length: unsafe extern "C" fn(*const c_void, usize, usize) -> u32,
            insert: unsafe extern "C" fn(*mut c_void, *const Position, u32, u32),
        }

        struct Initialization<'a, 'world> {
            builder: &'a mut Builder<'world>,
            data: &'a [DataReference],
        }

        unsafe extern "C" fn target(context: *const c_void, binding: usize) -> TargetPosition {
            let state = unsafe { &*context.cast::<Initialization<'_, '_>>() };
            let reference = &state.data[binding];
            let Some(scope) = reference.initialization.as_ref() else {
                return TargetPosition { scope: ptr::null(), offset: 0 };
            };
            TargetPosition { scope: ptr::from_ref(scope), offset: reference.element_layout().0 }
        }

        unsafe extern "C" fn length(context: *const c_void, domain: usize, binding: usize) -> u32 {
            let state = unsafe { &*context.cast::<Initialization<'_, '_>>() };
            u32::from(state.builder.lengths_equal(&state.data[binding].length, &state.data[domain].length))
        }

        unsafe extern "C" fn insert(context: *mut c_void, scope: *const Position, word: u32, single: u32) {
            let state = unsafe { &mut *context.cast::<Initialization<'_, '_>>() };
            let index = (single != 0).then_some(ownership::ApplicationIndex::Constant(0));
            state.builder.initialized.insert(unsafe { &*scope }.application_word(index, word));
        }

        unsafe extern "C" {
            #[link_name = "bootstrap.function_body::initialize_application_outputs"]
            fn initialize_application_outputs(outputs: prefix::DomainOutputs<'_>, host: Host);
        }

        let mut state = Initialization { builder: self, data };
        let host = Host { context: ptr::from_mut(&mut state).cast(), target, length, insert };
        unsafe { initialize_application_outputs(prefix::DomainOutputs::new(&interface.outputs), host) };
    }
    pub(super) fn application_output_scope(&mut self) -> usize {
        self.output_scopes += 1;
        self.output_scopes
    }
    pub(super) fn application_initialized(&self, data: &Data) -> bool {
        data.ty
            .components
            .iter()
            .all(|(_, offset)| self.application_field_initialized(data, *offset))
    }
    pub(super) fn application_field_initialized(&self, data: &Data, word: u32) -> bool {
        self.application_field_initialized_in(data, word, &self.initialized)
    }
    pub(super) fn application_field_initialized_in(
        &self,
        data: &Data,
        word: u32,
        initialized: &BTreeSet<Position>,
    ) -> bool {
        fn complete(builder:&Builder<'_>,scope:&Position,word:u32,length:Option<u32>,initialized:&BTreeSet<Position>,assuming:owned_presence::Presence)->bool{
            let scope=builder.resolve_owned_initialization(scope,Some(&assuming));
            let facts=initialized.iter().map(|position|builder.resolve_owned_initialization(position,Some(&assuming))).collect();
            let ready = match length {
                Some(length) => scope.application_prefix_initialized(length,word,&facts),
                None => scope.application_word_initialized(None,word,&facts),
            };
            if ready { return true; }
            match scope {
                Position::Conditional(when,a,b)=>complete(builder,&a,word,length,initialized,assuming.clone().and(when.as_ref().clone()))
                    &&complete(builder,&b,word,length,initialized,assuming.and(when.as_ref().clone().not())),
                Position::Both(a,b)=>complete(builder,&a,word,length,initialized,assuming.clone())
                    &&complete(builder,&b,word,length,initialized,assuming),
                Position::Indexed(choices,index)=>choices.iter().enumerate().all(|(element,choice)|complete(builder,choice,word,length,initialized,assuming.clone().and(owned_presence::Presence::indices(Comparison::Equal,index,ownership::ApplicationIndex::Constant(element as u32))))),
                _=>false,
            }
        }
        let Some(scope)=&data.initialization else{return true;};
        let length=(data.length.minimum()==data.length.maximum()).then(||data.length.minimum());
        complete(self,scope,word,length,initialized,owned_presence::Presence::All)
    }
    pub(super) async fn require_application_initialized(&mut self, data: &Data, span: Span) -> Result<Option<Box<returns::Returned>>> {
        let elements = if data.length.maximum() != 0
            && !matches!(data.elements, ElementFacts::Unknown | ElementFacts::Input(_) | ElementFacts::Cleanup(_))
        {
            let mut model = unsafe { self.world.call(self.element_model(&data.ty, &data.elements, (&data.residency, &[]), span)).await }?;
            self.resolve_owned_model(&mut model, None);
            let available = match model.as_ref() {
                returns::Returned::OwnedValue(value) => value.all_available(),
                returns::Returned::Dataset(data) => data.ownership == Ownership::Owned,
                _ => true,
            };
            if !available {
                return self.fail(span, "B227", "完整dataset交接需要全部活动拥有元素；移出位置须先补回");
            }
            unsafe { self.world.call(self.require_returned_initialized(&mut model, span)).await }?;
            Some(model)
        } else {
            None
        };
        if !self.application_initialized(data)
            && !self.defer_position_initialization(data.ty.components.iter().map(|(_,word)|data.initialization.as_ref().unwrap().application_word(None,*word)).collect(),"B142",span)? {
            return self.fail(
                span,
                "B142",
                "读取或 inout 借用了尚未完整初始化的 dataset；write 输出须先完整写入所需元素与字段",
            );
        }
        Ok(elements)
    }


    pub(super) fn application_frame(&mut self, span: Span) -> Result<Value> {
        if self.application.is_none() {
            return self.fail(
                span,
                "B266",
                "动态数据与 CPU／GPU program 调用属于普通 CPU 应用主流程",
            );
        }
        let ty = pointer_type();
        let regs = if let Some(regs) = self.application.as_ref().unwrap().frame.clone() {
            regs
        } else {
            let regs: Vec<_> = ty.components.iter().map(|(s, _)| self.reg(*s)).collect();
            self.application.as_mut().unwrap().frame = Some(regs.clone());
            regs
        };
        let frame = Value {
            proof: bounds::Proof::default(),
            literal: false,
            regs,
            ty,
            uniform: false,
            constant: None,
        };
        Ok(frame)
    }
    pub(super) async fn task_call(
        &mut self, name:&str, args:&Expressions, span:Span,
    ) -> Result<Option<returns::Returned>> {
        use returns::Returned;
        if !self.application_entry() || self.program.target != Target::Cpu {
            return self.fail(span,"B224","任务启动和等待属于普通CPU函数");
        }
        if name=="wait_task" {
            if args.len()!=1 { return self.fail(span,"B157","wait_task需要一个实际拥有任务"); }
            let Some(owner)=unsafe { self.world.call(self.evaluate_returned(&args.at(0),None)).await }? else {return Ok(None);};
            let Returned::OwnedValue(owner)=owner else {
                return self.fail(span,"B224","wait_task需要一个实际拥有任务");
            };
            if owner.value.ty.task_result().is_none() {
                return self.fail(span,"B224","wait_task需要一个实际拥有任务");
            }
            return unsafe { self.world.call(self.wait_task_value(owner.value, span, async |_, value| Ok(Some(value)))).await };
        }
        if args.len()<2 {
            return self.fail(span,"B157","start_task需要静态普通CPU函数、拥有参数记录和借用位置");
        }
        let worker=args.at(0);
        let worker=Self::user_owned_function(self.scope.source(),&worker)?;
        let crate::frontend::NameResolution::Unique(key)=self.world.resolve(
            worker,self.scope.module(),self.scope.imports(),true,
        ) else { return self.fail(span,"B157","找不到实际工作函数"); };
        let callee=self.world.functions[&key].clone();
        let f=&callee.function;
        let declared=f.params();
        if f.kind()!=FunctionKind::Value || f.target()!=Target::Cpu || f.c_abi()
            || declared.iter().any(|param|!matches!(param.access(),Access::Value|Access::Read|Access::Write|Access::InOut))
        {
            return self.fail(span,"B224","工作必须使用普通CPU值参数或read、write、inout位置");
        }
        let value_count=declared.iter().filter(|param|param.access()==Access::Value).count();
        if args.len()!=2+declared.len()-value_count {
            return self.fail(span,"B157","按值参数放入拥有记录，借用位置按声明顺序提供");
        }
        let source=args.at(1);
        let Some(mut input)=unsafe { self.world.call(self.evaluate_returned(&source,None)).await }? else {return Ok(None);};
        let mut datasets=Vec::new();
        residency::visit(&mut input,&mut residency::Input::new(0),&mut |data,_|datasets.push(data.clone()));
        for data in datasets {
            unsafe { self.world.call(self.require_application_initialized(&data,span)).await }?;
            self.application_cpu(&data,span)?;
        }
        let packed=self.returned_storage(&input);
        if packed.ty.fields.len()!=value_count {
            return self.fail(source.span(),"B162","任务拥有参数记录只包含实际按值参数");
        }
        let held=match input {
            Returned::OwnedValue(owner)=>Some(self.hold_binding(Binding::OwnedValue(owner))),
            _=>None,
        };
        let signature=cooperative::CallParameters::Declaration(&callee);
        let mut next_position=2;
        let positions=declared.iter().map(|param| {
            if param.access()==Access::Value {None}
            else {
                let arg=args.at(next_position);
                next_position+=1;
                Some(arg)
            }
        }).collect::<Vec<_>>();
        let mut field=0;
        let parameters=unsafe { self.world.call(call_arguments::build(self,
            signature,declared.len(),span,
            |index|positions[index].as_ref().map_or(source.span(),Expr::span),
            async |builder,index,parameter| {
                if let Some(arg)=&positions[index] {
                    let argument=unsafe { builder.world.call(call_arguments::source(builder,signature,index,parameter,arg)).await }?;
                    let available=match argument.as_ref() {
                        None | Some(cooperative::Argument::Reference(_)
                            | cooperative::Argument::Value(_)
                            | cooperative::Argument::OwnedReference { .. }
                            | cooperative::Argument::BorrowedData(_)) => true,
                        Some(cooperative::Argument::OwnedValue(value)) if parameter.access==Access::Read =>
                            value.place().is_some(),
                        _=>false,
                    };
                    if !available {
                        return builder.fail(arg.span(),"B224","任务位置尚不能交接该拥有值或Frame资源");
                    }
                    return Ok(argument);
                }
                let value=if let Some(held)=&held {
                    let Binding::OwnedValue(owner)=builder.env[held].clone() else {unreachable!()};
                    let value=builder.unpack_record(&owner,field);
                    if let Binding::OwnedValue(owner)=builder.env.get_mut(held).unwrap()
                        && let Some(payload)=owner.payloads[field].as_deref_mut()
                    {
                        payload.restrict_owned(&owned_presence::Presence::None);
                    }
                    value
                } else {
                    Returned::value(builder.record_component(&packed,field))
                };
                field+=1;
                Ok(Some(cooperative::Argument::resource(value)))
            },
        )).await }?;
        let Some(parameters)=parameters else {return Ok(None);};
        if let Some(held)=held {self.env.remove(&held);}
        let worker=unsafe { self.world.call(self.specialized_arguments(key,&parameters,None,span)).await }?;
        unsafe { self.world.call(self.native_function(worker,parameters,span,None,None,Some(packed))).await }
    }

    pub(super) async fn emit_task_start(&mut self,worker:&str,source:Value,arguments:Vec<CallArgument>,captured:view::Borrow,
        result:Ty,mut outputs:Vec<view::Borrow>,initialized:view::Borrow,guards:Vec<(usize, outputs::TaskGuard)>,conditional_positions:Vec<Position>,
        borrowed_arguments:BTreeMap<usize,Option<(Ty,Access)>>,dataset_writes:Vec<(Access, DataReference)>,
        retired_outputs:Vec<(Place,returns::Returned)>,memory:usize,call:usize,span:Span)
        -> Result<Option<returns::Returned>> {
        let output_places=native_function::task_output_places(&arguments,&borrowed_arguments,&guards);
        let formal_frame=usize::from(!matches!(arguments.first(),
            Some(CallArgument::Value{ty,..}) if ty.name=="__blink_frame"))*2;
        let (input_width, completed_inputs) = native_function::task_completion_parameters(
            arguments.iter().map(native_function::task_argument_slots), 0,
        );
        let first_completion = formal_frame + input_width;
        let mut packed=native_function::task_argument_packet(self,arguments,&borrowed_arguments).ok_or_else(||Diagnostic{
            source:self.scope.source().clone(),span,code:"B224",message:"任务参数布局过大".into(),
        })?;
        let overflow = || Diagnostic {
            source: self.scope.source().clone(), span, code: "B224", message: "任务完成布局过大".into(),
        };
        let tail=result.task_wait_layout().ok_or_else(&overflow)?.size;
        let output_layout=native_function::task_output_layout(&output_places,&mut packed.ty,tail).ok_or_else(&overflow)?;
        let tail=output_layout.tail;
        let drop_positions=output_layout.positions;
        let drop_datasets=output_layout.datasets;
        let selection=output_layout.selection;
        let mut work_output=Ty::unit();
        work_output.name="@task_output".into();
        work_output.size=tail;
        let mut completions=Vec::<view::TaskInputCompletion>::new();
        for completion in completed_inputs {
            let parent = completion.parent();
            let task=match parent {
                Some((parent,component))=>completions[parent].task.task_projection(view::TaskProjection::Returned(component,None)),
                None=>self.view_model.calls[call].arguments[&ValueIdentity::Register(completion.input()+formal_frame)].view_borrow(0),
            };
            let result = completion.result;
            let (layout,task_components)=self.task_wait_output_layout(&result,&task,span)?;
            let layout=layout.task_completion_storage().ok_or_else(&overflow)?;
            let offset = work_output.append_field_layout(&layout).ok_or_else(&overflow)?;
            let input=first_completion+2*completions.len();
            for part in 0..task_components.len() {
                let slot=result.components.len()+part;
                let (_,word)=layout.components[3+slot];
                let (payload,_)=layout.task_completion_payload();
                self.view_model.calls[call].arguments.insert(ValueIdentity::TaskCompletion(input,slot),
                    bounds::Proof::default().with_identity(ValueIdentity::TaskWorkCompletion(offset+payload,word-payload)));
            }
            work_output.fields.push((completions.len().to_string(),offset,Box::new(layout.clone())));
            completions.push(view::TaskInputCompletion{offset,result,layout,task,parent});
        }
        for component in view_contracts::components(&result) {
            let actual=outputs[component].at_call(&self.view_model.calls[call].arguments);
            outputs[component]=if actual.empty() || actual.pending() || actual.unresolved() {
                self.view_model.result(call,view_contracts::Output::Returned(view_contracts::ModelOutput::Value(component)))
            } else {
                actual
            };
        }
        packed.ty.arguments.push(work_output);
        let cleanup = if drop_positions.is_empty() && drop_datasets.is_empty() && !result.owns_resources() {
            None
        } else {
            Some(unsafe { self.world.call(self.task_completion_cleanup(&drop_positions, &drop_datasets, &selection, &result, span)).await }?)
        };
        let selector = if selection.is_empty() {
            None
        } else {
            Some(unsafe { self.world.call(self.task_selection(&packed, &result, &selection, span)).await }?)
        };
        let error_ty=Ty::task_start_error(source.ty.clone()).ok_or_else(||Diagnostic{
            source:self.scope.source().clone(),span,code:"B224",message:"任务错误载荷布局过大".into(),
        })?;
        let result=Ty::result(Ty::task(result),error_ty).ok_or_else(||Diagnostic{
            source:self.scope.source().clone(),span,code:"B224",message:"任务结果布局过大".into(),
        })?;
        let entry=self.reg(Scalar::U64);
        self.emit(InstKind::FunctionAddress(entry,CallTarget::Defined(worker.into())));
        let entry=Value { ty:Ty::scalar(Scalar::U64),regs:vec![entry],
            proof:bounds::Proof::default(),uniform:false,literal:false,constant:None };
        let cleanup_reg=self.reg(Scalar::U64);
        if let Some(cleanup)=cleanup {
            self.emit(InstKind::FunctionAddress(cleanup_reg,CallTarget::Defined(cleanup)));
        } else {
            self.emit(InstKind::Constant(cleanup_reg,Scalar::U64,0));
        }
        let cleanup=Value { ty:Ty::scalar(Scalar::U64),regs:vec![cleanup_reg],
            proof:bounds::Proof::default(),uniform:false,literal:false,constant:None };
        let (slots,storage)=self.local_slots(&packed.ty);
        for (slot,reg) in slots.into_iter().zip(packed.regs) { self.emit(InstKind::StoreLocal(slot,reg)); }
        let input=CallArgument::Reference { origin:None,ty:packed.ty,access:Access::Read,
            address:CallReference{storage:CallStorage::Local{base:storage.start,len:storage.len()},offset:None,word:0} };
        let frame=argument(self.application_frame(span)?);
        let mut values:Vec<_>=result.components.iter().map(|(s,_)|self.reg(*s)).collect();
        let error=self.reg(Scalar::U64);
        let mut start_arguments = vec![frame.clone(), input, argument(entry), argument(cleanup)];
        if let Some(selector) = selector {
            let reg = self.reg(Scalar::U64);
            self.emit(InstKind::FunctionAddress(reg, CallTarget::Defined(selector)));
            start_arguments.push(CallArgument::Value { ty: Ty::scalar(Scalar::U64), values: vec![reg], dataset_borrow: None, origin: None });
        }
        let mut call=runtime_call("task_start",start_arguments,
            Some(result.clone()),values.clone(),Some(error),self.failure_continuation(Vec::new()));
        if let InstKind::Call(call)=&mut call.kind {
            call.memory_use=Some(memory);
        }
        self.emit(call.kind);
        let payload=ir::align_up(4,result.align);
        let at=result.components.iter().position(|(_,word)|*word==payload).unwrap();
        let task=view::Borrow::source(view::Source::Task{captures:Box::new(captured),outputs,initialized:Box::new(initialized),guards: guards.into_iter().map(|(_, guard)| guard).collect(),completions});
        let mut proof={let mut component_proof=bounds::Proof::default();component_proof.set_view_borrow(at,task);component_proof};
        let error_type=(*result.variants[1].ty).clone();
        let error_input=payload+error_type.fields[1].1;
        for component in view_contracts::components(&source.ty){
            let word=source.ty.components[component].1;
            let at=result.components.iter().position(|(_,offset)|*offset==error_input+word).unwrap();
            proof.set_view_borrow(at,source.proof.view_borrow(component));
        }
        let mut error_regs=Vec::with_capacity(error_type.components.len());
        error_regs.push(values[1]);
        error_regs.extend(source.regs);
        let error=Value{ty:error_type,regs:error_regs,proof:bounds::Proof::default(),uniform:false,literal:false,constant:None};
        let failure=self.variant_value(result.clone(),1,Some(error));
        let failed=values[0];
        for (index,_) in result.components.iter().enumerate().filter(|(_,(_,word))|*word>=error_input) {
            let dst=self.reg(Scalar::U32);
            self.emit(InstKind::Select{dst,condition:failed,a:failure.regs[index],b:values[index]});
            values[index]=dst;
        }
        let value=Value{ty:result,regs:values,proof,uniform:false,literal:false,constant:None};
        let accepted=owned_presence::Presence::input(&self.result_condition(&value,span)?);
        unsafe { self.world.call(self.owned_when(&accepted,None,None,async |builder| {
            let owner=argument(builder.result_payload(&value,true).unwrap());
            let submit=|builder:&mut Builder<'_>| {
                for (_, reference) in &dataset_writes {
                    if reference.root.ty.components[0].0==Scalar::U32 {
                        let (stride,offset)=builder.application_reference_layout(reference);
                        let wide=builder.reg(Scalar::U64);
                        builder.emit(InstKind::Cast{dst:wide,src:offset.regs[0]});
                        let offset=Value{ty:Ty::scalar(Scalar::U64),regs:vec![wide],proof:bounds::Proof::default(),
                            literal:false,uniform:false,constant:None};
                        builder.application_address(reference.root.regs[0],reference.root.identity(),offset,
                            reference.element_layout().1.size,stride,reference.length.clone(),span)?;
                    }
                }
                let status=if let Some(pending)=builder.pending_error {
                    let status=builder.reg(Scalar::U64);
                    builder.emit(InstKind::LoadLocal(status,pending.slot()));
                    status
                } else {
                    builder.constant(Scalar::U64,0).regs[0]
                };
                let preparation=CallArgument::Value{
                    origin:None,ty:Ty::scalar(Scalar::U64),values:vec![status],dataset_borrow:None,
                };
                let error=builder.reg(Scalar::U64);
                let failure=builder.failure_continuation(Vec::new());
                builder.emit(runtime_call("task_submit",vec![frame,owner,preparation],None,Vec::new(),Some(error),failure).kind);
                Ok(())
            };
            let retired_datasets = dataset_writes.iter().filter_map(|(access, reference)|
                (*access == Access::Write && reference.element_layout().1.owns_resources()).then_some(reference)
            ).collect::<Vec<_>>();
            if retired_outputs.is_empty() && retired_datasets.is_empty() {
                return submit(builder);
            }
            let consumed=retired_outputs.iter().map(|(place,_)|place.clone()).collect();
            unsafe { builder.world.call(builder.cleanup_group(consumed,async |builder| {
                for (_,old) in retired_outputs {
                    unsafe { builder.world.call(builder.drop_returned(old,&view::Borrow::default(),span)).await }?;
                }
                for reference in retired_datasets {
                    unsafe { builder.world.call(builder.retire_application_elements(reference, span)).await }?;
                }
                submit(builder)
            })).await }
        })).await }?;
        if !conditional_positions.is_empty() {
            let positions=conditional_positions.into_iter()
                .map(|position|Position::selected(accepted.clone(),position,Position::Initialized)).collect::<Vec<_>>();
            self.forget_output_positions(&positions,span)?;
        }
        unsafe { self.world.call(self.task_value(value, residency::Residency::cpu())).await }.map(Some)
    }

    pub(super) fn task_wait_output_layout(&self,result:&Ty,sources:&view::Borrow,span:Span)->Result<(Ty,Vec<usize>)> {
        let task_components=result.task_components();
        let mut layout=result.task_wait_layout_for_sources(task_components.len()).ok_or_else(||Diagnostic{
            source:self.scope.source().clone(),span,code:"B224",message:"任务结果布局过大".into(),
        })?;
        let inputs=sources.sources.entries().filter_map(|(source,when)| {
            if self.path.overlaps(&when) && let view::Source::Task{completions,..}=source {
                Some(completions.iter())
            } else {
                None
            }
        }).flatten();
        native_function::merge_task_wait_outputs(&mut layout,inputs);
        Ok((layout,task_components))
    }

    pub(super) async fn complete_task_input_slots(&mut self,completions:&[view::TaskInputCompletion],
        layout:&Ty,slots:&[usize],base:u32,span:Span)->Result<()> {
        let mut outputs=Vec::<Arc<native_function::TaskCompletionOutput>>::new();
        for input in completions {
            let words=native_function::task_input_slots(layout,slots,input,base);
            let parent=input.parent.map(|(parent,component)|(outputs[parent].clone(),component));
            let output=Arc::new(native_function::TaskCompletionOutput{
                result:input.result.clone(),layout:input.layout.clone(),task_components:Default::default(),
                slots:words,task:input.task.clone(),parent,span,
            });
            unsafe { self.world.call(output.complete_if_ready(self)).await }?;
            outputs.push(output);
        }
        Ok(())
    }

    pub(super) async fn wait_task_value<T>(&mut self, mut owner: Value, span: Span,
        consume: impl std::ops::AsyncFnOnce(&mut Self, returns::Returned) -> Result<T>,
    ) -> Result<T> {
        let result=owner.ty.task_result().unwrap().clone();
        let sources=owner.proof.view_borrow(0);
        let writes=sources.task_projection(view::TaskProjection::Writes).restricted(&self.path);
        let memory=unsafe { self.world.call(self.call_address_memory([(writes,Some(Access::Write))],span)).await }?;
        owner.ty=Ty::scalar(Scalar::U64);
        let completion=self.task_completion_destination(owner.regs[0],&result,&sources);
        let identity=completion.and_then(|(_,identity)|identity);
        let (layout,task_components)=self.task_wait_output_layout(&result,&sources,span)?;
        let returned_words=result.components.len()+task_components.len();
        let storage_layout=layout.task_completion_storage().ok_or_else(||Diagnostic {
            source:self.scope.source().clone(),span,code:"B224",message:"任务完成布局过大".into(),
        })?;
        let (storage,local)=if let Some((address,_))=completion {
            let zero=self.constant(Scalar::U32,0).regs[0];
            (CallStorage::Indexed(IndexedSource::View{address,index:zero,stride:ElementStride::Constant(0)}),None)
        } else {
            let (slots,range)=self.local_slots(&storage_layout);
            native_function::initialize_task_completion(self,&storage_layout,&slots);
            let output=native_function::TaskCompletionOutput{
                result:result.clone(),layout:storage_layout.clone(),task_components:Default::default(),
                slots,task:sources.clone(),parent:None,span,
            };
            (CallStorage::Local{base:range.start,len:range.len()},Some(output))
        };
        let output=CallArgument::Reference { origin:None,ty:storage_layout,access:Access::InOut,
            address:CallReference{storage,offset:None,word:0} };
        let frame=argument(self.application_frame(span)?);
        let error=self.reg(Scalar::U64);
        let mut failure=self.failure_continuation(Vec::new());
        if let Some(FailureContinuation::Scope(scope))=&mut failure
            && let Some(output)=&local && output.has_owned_outputs() {
            scope.task_outputs.push(output.clone());
        }
        let mut call=runtime_call("task_wait",vec![frame,argument(owner),output],
            None,Vec::new(),Some(error),failure);
        if let InstKind::Call(call)=&mut call.kind {
            call.memory_use=Some(memory);
        }
        self.emit(call.kind);
        // In a cleanup group an error is saved while sibling destructors continue.
        let complete=async |builder:&mut Self| {
            let completion=completion.map(|(address,_)| {
                let zero=builder.constant(Scalar::U32,0).regs[0];
                let payload=builder.reg(Scalar::U32);
                builder.emit(InstKind::ViewLoad{dst:payload,address,index:zero,stride:ElementStride::Constant(0),word:Ty::TASK_COMPLETION_PAYLOAD});
                (address,payload)
            });
            let slots=local.as_ref().map_or(&[][..],|output|output.slots.as_slice());
            let mut regs=native_function::read_task_completion(builder,&layout,returned_words,slots,completion);
            let origins=regs.split_off(result.components.len());
            let returned=regs.iter().enumerate().map(|(component,reg)|Some(match identity {
                Some(identity)=>ValueIdentity::TaskCompletion(identity,component),
                None=>ValueIdentity::Register(*reg),
            })).collect();
            let initialized=sources.task_projection(view::TaskProjection::Initialized(returned)).restricted(&builder.path);
            let fact=address::Initialization {
                source:address::InitializationSource::Task(initialized),
                when:bounds::Condition::constant(true),
            };
            builder.initialized.extend(address::InitializationEffect::Position(fact).into_positions(&builder.path));
            let mut proof=bounds::Proof::default();
            if let Some(identity)=identity {
                proof.origins=regs.iter().enumerate().map(|(component,reg)|
                    bounds::origin_store::OriginList::from([ValueIdentity::Register(*reg),ValueIdentity::TaskCompletion(identity,component)])).collect();
            }
            for component in view_contracts::components(&result){
                let slot=native_function::task_return_index(&task_components,component);
                let source=identity.zip(slot).map(|(input,slot)|
                    ValueIdentity::TaskCompletion(input,result.components.len()+slot));
                let borrow=sources.task_projection(view::TaskProjection::Returned(component,source));
                let borrow=if let Some(slot)=slot {
                    let origin=origins[slot];
                    builder.bind_work_task_return_sources(&borrow,component,origin,0,&|builder,word| {
                        if let Some((address,payload))=completion {
                            let marker=builder.reg(Scalar::U32);
                            builder.emit(InstKind::ViewLoad{
                                dst:marker,address,index:payload,stride:ElementStride::Constant(1),word,
                            });
                            marker
                        } else {
                            local.as_ref().unwrap().payload_source(builder,word)
                        }
                    })
                }else{borrow};
                proof.set_view_borrow(component,borrow);
            }
            let result=Value{ty:result,regs,proof,uniform:false,literal:false,constant:None};
            unsafe { builder.world.call(builder.complete_task_owned_places(&sources,|_,_|Some(result.clone()),None,
                async |builder,completions|match &local {
                    Some(output)=>unsafe { builder.world.call(output.complete_inputs(builder,completions)).await },
                    None=>Ok(()),
                },span)).await }?;
            let result = if result.ty.size == 0 { returns::Returned::Unit } else { unsafe { builder.world.call(builder.task_value(result, residency::Residency::task_transfer())).await }? };
            consume(builder, result).await
        };
        if self.pending_error.is_none() {
            return complete(self).await;
        }
        let zero=self.constant(Scalar::U64,0).regs[0];
        let condition=self.reg(Scalar::Bool);
        self.emit(InstKind::Binary {
            dst:condition,op:BinaryOp::Compare(Comparison::Equal),a:error,b:zero,
        });
        let success=Value {
            ty:Ty::scalar(Scalar::Bool),regs:vec![condition],
            proof:bounds::Proof::condition(bounds::Condition::guard(bounds::Clause::zero_results([error]))),
            uniform:false,literal:false,constant:None,
        };
        let mut outcome=None;
        unsafe { self.world.call(self.conditional_blocks(success,async |builder| {
            outcome=Some(complete(builder).await?);
            Ok(())
        },async |builder|match &local {
            Some(output) if output.has_owned_outputs()=>unsafe { builder.world.call(output.complete_if_ready(builder)).await },
            _=>Ok(()),
        },span)).await }?;
        Ok(outcome.unwrap())
    }

    async fn task_value(&mut self, mut value: Value, location: residency::Residency) -> Result<returns::Returned> {
        use returns::Returned;
        let mut value=if value.ty.owns_resources() {
            value.proof=bounds::Proof::capture(&value);
            unsafe { self.world.call(self.template_returned(value,true)).await }?
        } else { Returned::value(value) };
        residency::visit(&mut value,&mut residency::Input::new(0),
            &mut |data,_| data.residency=location.clone());
        Ok(value)
    }

    fn application_call(
        &mut self,
        name: &str,
        args: Vec<Value>,
        result: Option<Ty>,
        span: Span,
        generation: Option<Arc<GeneratedOrigin>>,
    ) -> Result<Option<Value>> {
        let frame = self.application_frame(span)?;
        let values: Vec<_> = result
            .iter()
            .flat_map(|ty| &ty.components)
            .map(|(s, _)| self.reg(*s))
            .collect();
        let arguments = std::iter::once(frame).chain(args).map(argument).collect();
        let error=self.reg(Scalar::U64);
        let kind = runtime_call(
            name,
            arguments,
            result.clone(),
            values.clone(),
            Some(error),
            self.failure_continuation(Vec::new()),
        ).kind;
        if let Some(generation) = generation {
            self.code.push(Inst::generated(kind, generation));
        } else {
            self.emit(kind);
        }
        Ok(result.map(|ty| Value {
            proof: bounds::Proof::default(),
            literal: false,
            ty,
            regs: values,
            uniform: false,
            constant: None,
        }))
    }
    fn application_release(&self, handle: Reg) -> Inst {
        let frame = self.application.as_ref().unwrap().frame.clone().unwrap();
        runtime_call(
            "release",
            vec![
                CallArgument::Value { #[cfg(feature = "compiler")] origin: None, dataset_borrow:None, ty: pointer_type(), values: frame },
                CallArgument::Value { #[cfg(feature = "compiler")] origin: None,
                    dataset_borrow:None, ty: Ty::scalar(Scalar::U32),
                    values: vec![handle],
                },
            ],
            None,
            Vec::new(),
            None,
            None,
        )
    }

    pub(super) fn application_available(&self, data: &Data, span: Span) -> Result<()> {
        if !self.resolve_ownership(&data.ownership,None).available() {
            return self.fail(
                span,
                "B227",
                "dataset 尚未初始化或所有权已经移动，原绑定不能访问或再次转移",
            );
        }
        Ok(())
    }
    pub(super) fn application_handle_available(
        &self,
        identity: ValueIdentity,
        span: Span,
        resources: &[&Data],
        path:&bounds::Clause,
    ) -> Result<()> {
        let mut found = false;
        let mut usable = |data: &Data| {
            if data.root.proof.known_identity(0) == Some(identity)
                || self.owned_resource_borrow(data).restricted(path).resources().sources.contains(&view::Source::Data(identity))
            {
                found = true;
                match &data.ownership {
                    Ownership::Conditional(when) => self.condition_truth(&when.condition(), Some(&bounds::Condition::guard(path.clone()))) == Some(true),
                    ownership => ownership.available(),
                }
            } else {
                false
            }
        };
        let available = self.env.values().any(|binding| match binding {
            Binding::ApplicationData(data) => usable(data),
            Binding::OwnedValue(value) => value.any_resource(&mut usable),
            _ => false,
        }) || resources.iter().copied().any(usable);
        if found && !available {
            return self.fail(
                span,
                "B227",
                "dataset 在当前表达式中已移动，先前借用或元素位置不能继续消费",
            );
        }
        Ok(())
    }
    pub(super) async fn application_borrowed(&self,identity:ValueIdentity)->Result<bool>{Ok(unsafe { self.world.call(self.application_view_borrowed(identity)).await }?||self.application_position_borrowed(identity))}
    pub(super) fn application_position_borrowed(&self, identity: ValueIdentity) -> bool {
        self.env.iter().filter(|(name,_)|self.view_uses.used(name)).any(|(_,binding)| {
            let place = match binding {
                Binding::DataReference(reference) => return reference.sources.contains(&identity),
                Binding::Owned(owner) => &owner.place,
                Binding::AtomicBorrow(place) => place,
                _ => return false,
            };
            matches!(place.storage(), Place::ApplicationElement { sources, .. } if sources.contains(&identity))
        })
    }
    pub(super) fn application_movable(&mut self,data:&Data,retained:&view::Borrow,span:Span)->Result<()> {
        self.check_view_requirement(view::Requirement::Unborrowed{resource:self.owned_resource_borrow(data),borrow:retained.clone(),kind:view::Exclusion::Ownership,span})?;
        if self.application_position_borrowed(data.root.identity()) {
            return self.fail(
                span,
                "B227",
                "dataset 的元素仍被当前游标或位置借用，不能交接或覆盖整份所有权",
            );
        }
        Ok(())
    }
    fn application_root(&self, reg: Reg) -> Value {
        let mut value = Value {
            proof: bounds::Proof::default(),
            literal: false,
            ty: Ty::scalar(self.registers[reg]),
            regs: vec![reg],
            uniform: false,
            constant: None,
        };
        value.proof = bounds::Proof::capture(&value);
        value
    }
    pub(super) async fn application_value(&mut self, name: &str, span: Span) -> Result<Option<Data>> {
        let Some(Binding::ApplicationData(mut data)) = self.env.get(name).cloned() else {
            return Ok(None);
        };
        data.ownership=self.resolve_ownership(&data.ownership,None);
        data.residency=self.resolve_owned_residency(&data.residency,None);
        self.application_available(&data, span)?;
        self.prepare_owned_data(&data);
        data = unsafe { self.world.call(self.refresh_application_data(data,span)).await }?;
        if let Some(Binding::ApplicationData(source)) = self.env.get_mut(name) {
            source.root.proof = data.root.proof.clone();
            source.length.proof = data.length.proof.clone();
        }
        Ok(Some(data))
    }
    pub(super) async fn refresh_application_data(&mut self,mut data:Data,span:Span)->Result<Data> {
        if let Some(place)=&data.place {
            let value=unsafe { self.world.call(self.read_storage_value(place,span, None)).await }?;data.root.regs=vec![value.regs[0]];data.length.regs=vec![value.regs[1]];
            data.root.proof=bounds::Proof::capture(&data.root);
            data.length.proof=bounds::Proof::capture(&data.length).with_domains(Domains::from([IndexDomain::ApplicationLength(data.root.identity())]));
            data.length.constant=data.length.proof.known_value(&data.length.ty);
        }
        Ok(data)
    }
    pub(super) fn application_bind(&mut self, mut data: Data, mutable: bool) -> Data {
        data.place = None;
        data.root.proof = bounds::Proof::capture(&data.root);
        data.length.proof = bounds::Proof::capture(&data.length);
        if mutable {
            let ty=Ty::owned_dataset((data.ty.clone()).syntax(),data.count);let(slots,storage)=self.local_slots(&ty);
            let origin=Arc::new(GeneratedOrigin{reason:GenerationReason::DatasetBindSlots,trigger:self.source_site.clone().map(GenerationAnchor::Syntax)});
            self.code.push(Inst::generated(InstKind::StoreLocal(slots[0],data.root.regs[0]),origin.clone()));
            self.code.push(Inst::generated(InstKind::StoreLocal(slots[1],data.length.regs[0]),origin));
            let place=Place::Local(ty,slots,storage);self.initialize(&place);data.place=Some(place);
        }
        data
    }
    pub(super) async fn release_application_data(&mut self,keep:Option<&BTreeSet<String>>,retained:view::Borrow)->Result<()> {
        unsafe { self.world.call(self.cleanup_group(Vec::new(),async |builder|{
        let mut names=builder.env.iter()
            .filter(|(name,_)|!keep.is_some_and(|names|names.contains(*name)))
            .filter_map(|(name,binding)|match binding {
                Binding::ApplicationData(data) if data.ownership.may_own()
                    || matches!(builder.pending_error, Some(PendingError::Exit(_))) && data.owns_write_elements()
                    => Some(name.clone()),
                Binding::OwnedValue(value) if value.ownership!=Ownership::Borrowed
                    && (matches!(builder.pending_error,Some(PendingError::Exit(_)))||!matches!(value.place(),Some(Place::Reference{..})))=>Some(name.clone()),
                _=>None,
            }).collect::<Vec<_>>();
        names.sort_by_key(|name|{
            let temporary=name.strip_prefix("\0argument:").map(|index|index.parse::<usize>().unwrap());
            let declaration=match &builder.env[name]{Binding::OwnedValue(value)=>value.declaration,_=>0};
            (temporary.is_some(),temporary.unwrap_or(declaration))
        });
        while let Some(name)=names.pop(){
            let binding=builder.env[&name].clone();
            let mut remaining=retained.clone();
            for future in &names {
                if future.starts_with('\0'){
                    unsafe { builder.world.call(user_owned::cleanup_borrow(builder,&builder.env[future],&mut remaining)).await }?;
                }
            }
            // Implicit waits can update another destination before its own cleanup.
            if let Binding::ApplicationData(data) = &binding && data.owns_write_elements() {
                unsafe { builder.world.call(builder.drop_application_elements(&DataReference::direct(data.clone()), &remaining, builder.scope.span())).await }?;
            } else {
                unsafe { builder.world.call(builder.drop_binding(binding,&remaining,builder.scope.span())).await }?;
            }
            if name.starts_with('\0'){
                builder.env.remove(&name);
            }else{
                match builder.env.get_mut(&name){
                    Some(Binding::OwnedValue(value))=>value.mark_moved(),
                    Some(Binding::ApplicationData(data))=>data.ownership=Ownership::Moved,
                    _=>{},
                }
            }
        }
        Ok(())
            })).await }
    }
    pub(super) fn application_data_type(
        &self,
        data: &mut Data,
        ty: &Ty,
        count: Option<u32>,
        span: Span,
    ) -> Result<()> {
        self.require_same(ty, &data.ty, span)?;
        if let Some(count) = count {
            if data.length.minimum() != count || data.length.maximum() != count {
                return self.fail(span, "B167", "dataset 实际长度未满足声明的固定形状");
            }
            data.count = Some(count);
        }
        Ok(())
    }
    pub(super) async fn application_declare(
        &mut self,
        annotation: &TypeName,
        name: &str,
        span: Span,
    ) -> Result<()> {
        self.application_frame(span)?;
        let scope = &self.scope;
        let ty = unsafe { self.world.call(self.world.ty(
            annotation,
            scope.source(),
            span,
            scope.module(),
            scope.imports(),
        )).await }?;
        let count = unsafe { self.world.call(self.world.shape(
            &annotation.count,
            scope.source(),
            span,
            scope.module(),
            scope.imports(),
        )).await }?;
        let slots = self.local_slots(&Ty::owned_dataset((ty.clone()).syntax(), count)).0;
        let handle = self.reg(Scalar::U32);
        let length = self.reg(Scalar::U32);
        // These are absent compile-time values. No native initialization or placeholder allocation is emitted.
        let value = |reg| Value {
            proof: bounds::Proof::default(),
            literal: false,
            ty: Ty::scalar(Scalar::U32),
            regs: vec![reg],
            uniform: false,
            constant: None,
        };
        let elements=ElementFacts::Unknown;
        self.env.insert(
            name.into(),
            Binding::ApplicationData(Box::new(DataPayload {
            prefixes: prefix::Fields::default(),
                elements,
                root: value(handle),
                length: value(length),
                place: Some(Place::Local(Ty::owned_dataset((ty.clone()).syntax(),count),slots.to_vec(),slots[0]..slots[1]+1)),
                initialization: None,
                ty,
                count,
                ownership: Ownership::Moved,
                access: Access::InOut,
                residency: residency::Residency::default(),
                layout: DataLayout::Declared,
            })),
        );
        Ok(())
    }
    pub(super) async fn application_assign(
        &mut self,
        name: &str,
        target: Data,
        op: &str,
        rhs: &Expr,
        span: Span,
    ) -> Result<()> {
        if op != "=" {
            return self.fail(
                span,
                "B124",
                "dataset 赋值交接整份拥有资源，不支持数值复合运算",
            );
        }
        if target.ownership == Ownership::Borrowed {
            return self.fail(span, "B227", "借用的 dataset 不能替换其资源所有者");
        }
        let Some(mut value) = unsafe { self.world.call(self.application_resource(rhs, span)).await }? else {
            return Ok(());
        };
        self.application_data_type(&mut value, &target.ty, target.count, span)?;
        self.view_uses.after(span);
        if matches!(&self.env[name], Binding::ApplicationData(data) if data.ownership == Ownership::Owned)
        {
            let old = unsafe { self.world.call(self.application_value(name, span)).await }?.unwrap();
            unsafe { self.world.call(self.drop_returned(returns::Returned::Dataset(old),&view::Borrow::default(),span)).await }?;
        }
        let place=target.place.unwrap();let packed=self.returned_storage(&returns::Returned::Dataset(value.clone()));
        let origin=Arc::new(GeneratedOrigin{reason:GenerationReason::DatasetAssignSlots,trigger:self.source_site.clone().map(GenerationAnchor::Syntax)});
        unsafe { self.world.call(self.write_storage_value(&place,&packed,span,Some(origin))).await }?;value.place=Some(place);
        value.count = target.count;
        value.ownership = Ownership::Owned;
        value.access = Access::InOut;
        value.root.proof = bounds::Proof::capture(&value.root);
        value.length.proof = bounds::Proof::capture(&value.length);
        self.env
            .insert(name.into(), Binding::ApplicationData(value));
        Ok(())
    }
    #[inline(never)]
    pub(super) async fn application_resource(&mut self, expr: &Expr, span: Span) -> Result<Option<Data>> {
        match unsafe { self.world.call(self.evaluate_returned(expr, None)).await }? {
            Some(returns::Returned::Dataset(data)) => Ok(Some(data)),
            None => Ok(None),
            _ => self.fail(span, "B224", "dataset 资源需要同类型拥有值，不能由普通值或聚合整体替代"),
        }
    }
    #[inline(never)]
    pub(super) async fn move_application_dataset(&mut self, name: &str, span: Span) -> Result<Option<Data>> {
        self.application_frame(span)?;
        let Some(mut data) = unsafe { self.world.call(self.application_value(name, span)).await }? else {
            return self.fail(span, "B224", "dataset 移动需要应用拥有的实际资源");
        };
        if data.ownership != Ownership::Owned {
            return self.fail(span, "B227", "借用的 dataset 不能移动或作为拥有资源返回");
        }
        if self.application_position_borrowed(data.root.identity()) {
            return self.fail(span, "B227", "dataset的元素仍被游标或位置借用，不能移动拥有值");
        }
        if let Some(Binding::ApplicationData(source)) = self.env.get_mut(name) {
            source.ownership = Ownership::Moved;
            source.residency = residency::Residency::default();
        }
        data.place = None;
        Ok(Some(data))
    }
    #[inline(never)]
    pub(super) async fn resize_application_dataset(&mut self, args: &Expressions, span: Span) -> Result<Option<Data>> {
        if args.len() != 3 {
            return self.fail(span, "B266", "resize(data,length,fill) 消费拥有的 CPU dataset，以同型值初始化新增位置");
        }
        let Some(returned) = unsafe { self.world.call(self.evaluate_returned(&args.at(0), None)).await }? else { return Ok(None); };
        let returns::Returned::Dataset(data) = returned else {
            return self.fail(args.at(0).span(), "B224", "resize 需要一份拥有的 dataset");
        };
        let data = unsafe { self.world.call(self.refresh_application_data(data, span)).await }?;
        if data.ownership != Ownership::Owned {
            return self.fail(args.at(0).span(), "B227", "dataset 借用不拥有调整存储长度的权利");
        }
        unsafe { self.world.call(self.require_application_initialized(&data, span)).await }?;
        self.application_cpu(&data, span)?;
        let input=self.hold_binding(Binding::ApplicationData(data.clone()));
        let Some(length) = unsafe { self.world.call(self.expr(&args.at(1))).await }? else { return Ok(None); };
        self.require_same(&Ty::scalar(Scalar::U32), &length.ty, args.at(1).span())?;
        let Some(mut returned) = unsafe { self.world.call(self.evaluate_returned(&args.at(2), Some(&data.ty))).await }? else { return Ok(None); };
        unsafe { self.world.call(self.check_returned_type(&mut returned, &data.ty, args.at(2).span())).await }?;
        unsafe { self.world.call(self.require_returned_initialized(&mut returned, args.at(2).span())).await }?;
        let fill = self.returned_storage(&returned);
        if fill.ty.contains_views() {
            return self.fail(args.at(2).span(), "B224", "resize 填充值不能复制 view 借用图");
        }
        let pending=match &returned {
            returns::Returned::OwnedValue(value)=>Some(self.hold_binding(Binding::OwnedValue(value.clone()))),
            returns::Returned::Dataset(data)=>Some(self.hold_binding(Binding::ApplicationData(data.clone()))),
            _=>None,
        };
        let mut retained = fill.proof.typed_view_borrow(&fill.ty);
        self.view_uses.invocation(span);
        retained.union(&unsafe { self.world.call(self.view_uses.all(self,&[view_liveness::Transfer::OwnedData(&data)])).await }?);
        self.application_movable(&data, &retained, span)?;
        let owns_fill = fill.ty.owns_resources();
        if owns_fill {
            let exact = data.length.minimum() == data.length.maximum()
                && length.minimum() == length.maximum()
                && data.length.maximum().checked_add(1) == Some(length.minimum());
            let sources = data.length.component_origins(0);
            let offset = length.proof.domains(0).iter().copied().any(|domain|
                matches!(domain, IndexDomain::Offset(base, 1) if sources.contains(&base)));
            if !exact && !offset {
                return self.fail(args.at(1).span(), "B224", "拥有填充值只能移动到已证明不回绕且恰好新增的一项，不能广播复制或截短拥有元素");
            }
        }
        let incoming = self.capture_element_model(&data, &[], returned, None);
        let growth = bounds::Condition::comparison(Comparison::Greater, &length, &data.length);
        let grows = growth.truth_in(&self.path);
        let elements = if grows == Some(false) {
            data.elements
        } else if data.length.maximum() == 0 {
            ElementFacts::Known(incoming)
        } else if owns_fill {
            let appended = bounds::Condition::element_index(0, bounds::Operand::of(&data.length, 0));
            ElementFacts::Known(incoming).selected(data.elements, &appended)
        } else if let ElementFacts::Known(mut previous)=data.elements {
            if let Some(value)=previous.view_value_mut(){
                let present=bounds::Condition::selected(ownership::ApplicationIndex::of(&data.length),0).negate();
                value.proof.under_path(&value.ty,&present.assume(&bounds::Clause::default(),true));
            }
            if grows == Some(true) {
                previous.join(*incoming,true,None);
            } else {
                let mut combined = previous.clone();
                combined.join(*incoming,true,None);
                previous.join(*combined,true,Some(&growth.negate()));
            }
            ElementFacts::Known(previous)
        }else{data.elements.common(ElementFacts::Known(incoming))};
        let (slots, storage) = self.local_slots(&fill.ty);
        let origin = Arc::new(GeneratedOrigin {
            reason: GenerationReason::DatasetResizeFill,
            trigger: self.source_at(args.at(2).span(), SourceSyntax::Expression).map(GenerationAnchor::Syntax),
        });
        for (slot, reg) in slots.into_iter().zip(fill.regs.iter().copied()) {
            self.code.push(Inst::generated(InstKind::StoreLocal(slot, reg), origin.clone()));
        }
        let argument = CallArgument::Reference { #[cfg(feature = "compiler")] origin: None, ty: fill.ty.clone(), access: Access::Read, address: CallReference {
            storage: CallStorage::Local { base: storage.start, len: storage.len() }, offset: None, word: 0,
        } };
        let result=self.resize_application_storage(data.root,data.ty,length,elements,argument,&[&fill],span)?;
        if let Some(pending)=pending{self.env.remove(&pending);}
        self.env.remove(&input);
        Ok(Some(result))
    }
    fn resize_application_storage(&mut self,root:Value,ty:Ty,mut length:Value,elements:ElementFacts,fill:CallArgument,snapshots:&[&Value],span:Span)->Result<Data> {
        let frame = self.application_frame(span)?;
        let resource = root.proof.view_borrow(0);
        let reg = self.reg(Scalar::U32);
        let call_origin = Arc::new(GeneratedOrigin {
            reason: GenerationReason::DatasetResizeCall,
            trigger: self.source_at(span, SourceSyntax::Expression).map(GenerationAnchor::Syntax),
        });
        let error=self.reg(Scalar::U64);
        self.code.push(Inst::generated(runtime_call("resize", vec![
            argument(frame), argument(root), argument(length.clone()),
            fill,
        ], Some(Ty::scalar(Scalar::U32)), vec![reg],Some(error),self.failure_continuation(Vec::new())).kind, call_origin));
        // Frame 槽位及已有资源来源保持；新 SSA 身份仍区分旧长度／下标版本。
        let mut handle = self.application_root(reg);
        handle.proof.set_view_borrow(0, resource);
        length.literal = false;
        length.proof = bounds::Proof::capture(&length).with_domains(Domains::from([
            IndexDomain::ApplicationLength(handle.identity()),
        ]));
        let data = Box::new(DataPayload {
            prefixes: prefix::Fields::default(),
            elements,
            root: handle, place: None, initialization: None, ty, length,
            ownership: Ownership::Owned, access: Access::InOut, count: None, residency: residency::Residency::cpu(), layout:DataLayout::Declared,
        });
        self.complete_application_elements(&DataReference::direct(data.clone()), data.elements.known(), snapshots, span, Arc::new(GeneratedOrigin {
            reason: GenerationReason::DatasetResizeComplete,
            trigger: self.source_at(span, SourceSyntax::Expression).map(GenerationAnchor::Syntax),
        }))?;
        Ok(data)
    }
    pub(super) async fn take_last_application_dataset(&mut self,args:&Expressions,span:Span)->Result<Option<Data>> {
        if args.len()!=2{return self.fail(span,"B266","take_last(data,output)消费非空CPU dataset并交出唯一尾值");}
        let source=&args.at(0);
        let output=&args.at(1);
        let Some(returns::Returned::Dataset(data))=unsafe { self.world.call(self.evaluate_returned(source,None)).await }? else {
            if !self.flow.continues(){return Ok(None);}
            return self.fail(source.span(),"B224","take_last需要一份拥有的dataset");
        };
        let data=unsafe { self.world.call(self.refresh_application_data(data,span)).await }?;
        if data.ownership!=Ownership::Owned{return self.fail(source.span(),"B227","dataset借用不能交出尾元素或缩短存储");}
        unsafe { self.world.call(self.require_application_initialized(&data,span)).await }?;self.application_cpu(&data,span)?;
        let one=self.constant(Scalar::U32,1);let last=self.binary("-",data.length.clone(),one,span,None)?;
        if !self.index_in(&last,IndexDomain::ApplicationData(data.root.identity()),data.length.minimum(),None) {
            return self.fail(source.span(),"B137","take_last需要由原长度条件证明输入非空");
        }
        self.observe_bounds(&data.length);
        let held=self.hold_binding(Binding::ApplicationData(data.clone()));
        let destination=unsafe { self.world.call(self.mutable_place(output,Access::Write)).await }?;
        if !self.flow.continues(){return Ok(None);}
        let Some(destination)=destination else{return self.fail(output.span(),"B227","take_last输出需要同元素类型的可写位置");};
        self.require_same(&data.ty,destination.ty(),output.span())?;
        let place=Self::application_element(&data,&last,(last.minimum(),last.maximum()));
        let packed=unsafe { self.world.call(self.read_storage_value(&place,span,None)).await }?;
        let mut value=if data.ty.owns_resources(){unsafe { self.world.call(self.materialize_element(&DataReference::direct(data.clone()),Some(packed),&place)).await }?}else{returns::Returned::value(packed)};
        unsafe { self.world.call(self.require_returned_initialized(&mut value,span)).await }?;
        self.env.remove(&held);
        self.view_uses.invocation(span);let retained=unsafe { self.world.call(self.view_uses.all(self,&[])).await }?;
        self.application_movable(&data,&retained,span)?;
        if data.ty.owns_resources(){
            let old=if matches!(destination.storage(),Place::ApplicationElement{..}){unsafe { self.world.call(self.application_owned_argument(&destination, false, span)).await }?}else{self.owned_place_model(&destination)};
            self.view_uses.after(span);
            unsafe { self.world.call(self.store_owned_returned(destination,old,value,span)).await }?;
        }
        else {
            let packed=self.returned_storage(&value);unsafe { self.world.call(self.write_storage_value(&destination,&packed,span,None)).await }?;
            unsafe { self.world.call(self.assign_owned_proof(&destination,bounds::Proof::capture(&packed),packed.uniform)).await }?;self.initialize(&destination);
        }
        // A shrinking Frame never reads fill; the moved tail has no second owner there.
        let fill=argument(self.constant(Scalar::U64,0));
        self.resize_application_storage(data.root,data.ty,last,data.elements,fill,&[],span).map(Some)
    }
    pub(super) async fn dataset_constructor_type(world:&World,scope:&LexicalScope,explicit:&[GenericArgument],arguments:usize,span:Span)->Result<(Ty,Option<u32>)> {
        if !(1..=2).contains(&explicit.len())||!(1..=2).contains(&arguments) {
            return scope.source().fail(span,"B266","dataset<T>(length) 需要元素类型和一个 u32 长度");
        }
        let GenericArgument::Type(element) = &explicit[0] else {
            return scope.source().fail(span, "B266", "dataset<T> 需要元素类型");
        };
        if element.dataset {
            return scope.source().fail(span,"B232","资源包装不能直接嵌套；子资源通过记录字段表达");
        }
        if element.tile {
            return scope.source().fail(
                span,
                "B266",
                "dataset 的元素是普通值，不是另一份 dataset 或 tile 所有权",
            );
        }
        let ty = unsafe { world.call(world.ty(element,scope.source(),span,scope.module(),scope.imports())).await }?;
        let count = if let Some(argument) = explicit.get(1) {
            let Some(shape) = argument.borrowed_shape() else {
                return scope.source().fail(span, "B266", "dataset<T,N> 的 N 需要静态 u32 形状");
            };
            unsafe { world.call(crate::check::borrowed_shape(
                world,
                Some(shape),
                scope.source(),
                span,
                scope.module(),
                scope.imports(),
            )).await }?
        } else {
            None
        };
        Ok((ty,count))
    }
    #[inline(never)]
    pub(super) async fn create_application_dataset(&mut self, expr:&Expr, explicit:&[GenericArgument],args:&Expressions,span:Span)->Result<Option<Data>> {
        self.application_frame(span)?;
        let(ty,count)=unsafe { self.world.call(Self::dataset_constructor_type(self.world,&self.scope,explicit,args.len(),span)).await }?;
        let Some(mut length) = unsafe { self.world.call(self.expr(&args.at(0))).await }? else {
            return Ok(None);
        };
        self.require_same(&Ty::scalar(Scalar::U32), &length.ty, args.at(0).span())?;
        if (ty.owns_resources() || ty.contains_views()) && length.maximum() != 0 && args.len() != 2 {
            return self.fail(span, "B224", "资源或view元素的非空dataset构造需要静态生成函数逐个交付实际值");
        }
        length.literal = false;
        if count.is_some_and(|count| length.minimum() != count || length.maximum() != count) {
            return self.fail(
                span,
                "B266",
                "固定形状 dataset 的创建长度必须与声明的 const 形状相同",
            );
        }
        let resources = &mut self.functions.resources;
        let index = resources.types.iter().position(|item| *item == ty).unwrap_or_else(|| {
            let index = resources.types.len();
            resources.types.push(ty.clone());
            index
        });
        let handle = self
            .application_call(
                &format!("allocate_{index}"),
                vec![length.clone()],
                Some(Ty::scalar(Scalar::U32)),
                span,
                Some(Arc::new(GeneratedOrigin {
                    reason: GenerationReason::DatasetAllocate,
                    trigger: self.source_at(expr.span(), SourceSyntax::Expression).map(GenerationAnchor::Syntax),
                })),
            )?
            .unwrap();
        let handle = self.application_root(handle.regs[0]);
        length.proof = bounds::Proof::capture(&length).with_domains(Domains::from([
            IndexDomain::ApplicationLength(handle.identity()),
        ]));
        let elements=ElementFacts::Unknown;
        let mut data=Box::new(DataPayload {
            prefixes: prefix::Fields::default(),
            elements,
            root: handle,
            place: None,
            initialization: if ty.zero_valid(){None}else{Some(Position::Parameter(self.application_output_scope(),0))},
            ty,
            length,
            count,
            ownership: Ownership::Owned,
            access: Access::InOut,
            residency: residency::Residency::cpu(),
            layout: DataLayout::Declared,
        });
        if let Some(factory)=args.get(1) {
            data.elements=match unsafe { self.world.call(self.initialize_application_elements(&data,&factory,span)).await }?{Some(model)=>ElementFacts::Known(model),None=>ElementFacts::Unknown};
            data.initialization=None;
        } else {
            let mut elements=unsafe { self.world.call(self.unknown_element_model(&data.ty,(&data.residency,&[]))).await }?;
            let value=elements.view_value_mut().unwrap();
            for component in view_contracts::components(&value.ty) {
                value.proof.set_view_borrow(component,view::Borrow::source(view::Source::Inactive));
            }
            data.elements=application::ElementFacts::Known(elements);
        }
        Ok(Some(data))
    }
    // Generate actual element storage with the original resource owner.
    async fn initialize_application_elements(&mut self,data:&Data,factory:&Expr,span:Span)->Result<Option<Box<returns::Returned>>> {
        let (name,explicit)=match factory.kind() {
            ExprKind::Name(name)=>(name,None),
            ExprKind::FunctionRef(name,args)=>(name,Some(args)),
            _=>return self.fail(factory.span(),"B224","dataset生成函数需要明确静态函数引用"),
        };
        let key=self.world.resolve(name,self.scope.module(),self.scope.imports(),true).unique()
            .ok_or_else(||Diagnostic{source:self.scope.source().clone(),span:factory.span(),code:"B158",message:format!("未知生成函数 {name}")})?;
        let trigger=self.source_at(factory.span(),SourceSyntax::Expression);
        let origin=|reason|Arc::new(GeneratedOrigin{reason,trigger:trigger.clone().map(GenerationAnchor::Syntax)});
        let cursor=origin(GenerationReason::DatasetInitializeCursor);
        let scalar=Ty::scalar(Scalar::U32);let zero=self.constant_with_origin(Scalar::U32,0,Some(cursor.clone()));let index_reg=self.reg(Scalar::U32);
        let mut proof=bounds::for_cursor(&zero,&data.length,false);
        for identity in data.length.component_origins(0) { proof.mark_domain(0,IndexDomain::Upper(identity,1)); }
        let index=Value{ty:scalar.clone(),regs:vec![index_reg],proof,uniform:false,literal:false,constant:None};
        let arguments=vec![Argument::Value(index.clone())];
        let explicit=match explicit.as_ref() {
            Some(arguments)=>Some(unsafe { self.world.call(self.scope.bindings().arguments(self.world,arguments,
                (self.scope.source(),self.scope.module(),self.scope.imports()),factory.span())).await }?),
            None=>None,
        };
        let instance=unsafe { self.world.call(self.specialized_arguments(key,&arguments,explicit.as_deref(),factory.span())).await }?;
        let function=&instance.definition.function;
        if function.kind()!=FunctionKind::Value || function.target()!=Target::Cpu || function.params().len()!=1 || function.params().at(0).access()!=Access::Value {
            return self.fail(factory.span(),"B224","dataset生成函数接收一个按值u32下标并返回一个元素，使用普通on cpu函数");
        }
        if data.length.maximum()==0 {
            let definition=&instance.definition;
            let parameter=unsafe { self.world.call(instance.parameter(self.world,function.params().at(0))).await }?;
            let input=unsafe { self.world.call(cooperative::parameter_type(self.world,&parameter,
                (&definition.source,&definition.module,&definition.imports,definition.function.kind()),self.program.target)).await }?;
            self.require_same(&scalar,&input,factory.span())?;
            let result_name=unsafe { self.world.call(instance.bindings.type_name(self.world,&function.result(),
                (&definition.source,&definition.module,&definition.imports),function.span())).await }?;
            let output=unsafe { self.world.call(self.world.ty(&result_name,&definition.source,function.span(),&definition.module,&definition.imports)).await }?;
            self.require_same(&data.ty,&output,factory.span())?;
            return Ok(None);
        }
        let slot=self.local_slots(&scalar).0[0];self.code.push(Inst::generated(InstKind::StoreLocal(slot,zero.regs[0]),cursor));
        let condition_origin=origin(GenerationReason::DatasetInitializeCondition);
        let outer=std::mem::take(&mut self.code);self.code.push(Inst::generated(InstKind::LoadLocal(index_reg,slot),condition_origin.clone()));
        let test=self.reg(Scalar::Bool);self.code.push(Inst::generated(InstKind::Binary{dst:test,op:ir::BinaryOp::Compare(ir::Comparison::Less),a:index_reg,b:data.length.regs[0]},condition_origin));
        let condition=std::mem::take(&mut self.code);
        // 构造拥有者的可结束范围就是原游标之前的初始化前缀；Frame仍持有完整分配。
        let mut prefix=data.clone();prefix.length=index.clone();prefix.count=None;prefix.initialization=None;
        let owner=self.hold_binding(Binding::ApplicationData(prefix));
        let Some(mut returned)=unsafe { self.world.call(self.invoke_returned(instance,arguments,span,Some(origin(GenerationReason::DatasetInitializeCall)),None)).await }? else{return self.fail(span,"B224","dataset生成函数必须交付一个实际元素");};
        unsafe { self.world.call(self.check_returned_type(&mut returned,&data.ty,span)).await }?;unsafe { self.world.call(self.require_returned_initialized(&mut returned,span)).await }?;
        let ordinal=index.identity();
        let mut model=returned.clone();
        residency::visit(&mut model,&mut residency::Input::new(0),&mut|resource,input|{
            let depth=input.fields.iter().filter(|part|matches!(part,residency::Part::Elements)).count();
            resource.residency=resource.residency.output_bound(&bounds::OutputBindings::from([(ordinal,ValueIdentity::ElementIndex(depth))]));
        });
        fn bind_indices(returned:&mut returns::Returned,ordinal:ValueIdentity,depth:usize){
            let bindings=bounds::OutputBindings::from([(ordinal,ValueIdentity::ElementIndex(depth))]);
            let value=match returned{returns::Returned::Value(value)=>Some(value.as_mut()),returns::Returned::OwnedValue(value)=>Some(&mut value.value),returns::Returned::Dataset(data)=>{data.length.proof=bounds::Proof::capture_output(&data.length,&bindings);Some(&mut data.root)},returns::Returned::Unit=>None};
            if let Some(value)=value{value.proof=bounds::Proof::capture_output(value,&bindings);}
            match returned{
                returns::Returned::OwnedValue(value)=>for child in value.payloads.iter_mut().flatten(){bind_indices(child,ordinal,depth);},
                returns::Returned::Dataset(data)=>if let Some(elements)=data.elements.known_mut(){bind_indices(elements,ordinal,depth+1);},
                _=>{},
            }
        }
        bind_indices(&mut model,ordinal,0);
        let elements=self.capture_element_model(data,&[],model,None);let value=self.returned_storage(&returned);
        if let Some(Binding::ApplicationData(prefix))=self.env.get_mut(&owner){prefix.elements=application::ElementFacts::Known(elements.clone());}
        // 原factory合同形成的模型交给此前捕获的同一前缀事实，不重建代码或调用图。
        native_function::calls(&mut self.code,&mut |call|{
            if let Some(FailureContinuation::Scope(scope))=&mut call.failure {
                if let Some(Binding::ApplicationData(prefix))=scope.env.get_mut(&owner){prefix.elements=application::ElementFacts::Known(elements.clone());}
            }
        });
        let pending=match &returned {
            returns::Returned::OwnedValue(value)=>Some(self.hold_binding(Binding::OwnedValue(value.clone()))),
            returns::Returned::Dataset(data)=>Some(self.hold_binding(Binding::ApplicationData(data.clone()))),
            _=>None,
        };
        let stride = application_data_stride(data);
        let words = projected_application_words(&data.ty, 0);
        self.write_application_place(data.root.regs[0],data.root.identity(),index_reg,stride,&words,value,span,Some(origin(GenerationReason::DatasetInitializeWrite)))?;
        if let Some(pending)=pending{self.env.remove(&pending);}
        let advance=origin(GenerationReason::DatasetInitializeAdvance);
        let one=self.constant_with_origin(Scalar::U32,1,Some(advance.clone())).regs[0];let next=self.reg(Scalar::U32);self.code.push(Inst::generated(InstKind::Binary{dst:next,op:ir::BinaryOp::IAdd,a:index_reg,b:one},advance.clone()));self.code.push(Inst::generated(InstKind::StoreLocal(slot,next),advance));
        let body=std::mem::replace(&mut self.code,outer);self.code.push(Inst::generated(InstKind::Loop{condition,test,body},origin(GenerationReason::DatasetInitializeLoop)));
        self.complete_application_elements(&DataReference::direct(data.clone()), Some(elements.as_ref()), &[], span, origin(GenerationReason::DatasetInitializeComplete))?;
        self.env.remove(&owner);
        Ok(Some(elements))
    }
    pub(super) async fn complete_application_writes(&mut self, written: impl Fn(&Self,&Data) -> bool, span: Span) -> Result<()> {
        let path = self.residency_path();
        let eligible = |data: &Data| {
            data.root.ty == Ty::scalar(Scalar::U32)
                && data.elements.known().is_some()
                && self.resolve_ownership(&data.ownership, None).available()
                && self.residency.known_at(&data.residency, Target::Cpu, &path)
                && written(self, data)
        };
        let mut completed = BTreeSet::new();
        let mut writes = Vec::new();
        for (name, binding) in &self.env {
            if let Binding::DataReference(reference) = binding {
                if eligible(&reference.data) && completed.insert(reference.root.identity()) {
                    writes.push((name.clone(), Vec::new(), reference.data.clone()));
                }
                continue;
            }
            view::for_each_data_path(binding, |fields, resource, _| {
                if eligible(resource) && completed.insert(resource.root.identity()) {
                    writes.push((name.clone(), fields.to_vec(), resource.clone()));
                }
            });
        }
        let origin = Arc::new(GeneratedOrigin {
            reason: GenerationReason::DatasetWriteComplete,
            trigger: self.source_site.clone().map(GenerationAnchor::Syntax),
        });
        for (name, fields, mut data) in writes {
            if let Binding::OwnedValue(owner) = &self.env[&name] {
                let mut resource = returns::Returned::OwnedValue(owner.clone());
                for field in fields {
                    let returns::Returned::OwnedValue(mut owner) = resource else { unreachable!() };
                    resource = if owner.value.ty.has_variants() {
                        unsafe { self.world.call(self.load_owned_value(&mut owner, span)).await }?;
                        unsafe { self.world.call(self.unpack_variant(&owner, field)).await }?
                    } else {
                        self.unpack_record(&owner, field)
                    };
                }
                let returns::Returned::Dataset(projected) = resource else { unreachable!() };
                data.place = projected.place;
                data.root.regs = projected.root.regs;
                data.length.regs = projected.length.regs;
            }
            let data = unsafe { self.world.call(self.refresh_application_data(data, span)).await }?;
            self.complete_application_elements(&DataReference::direct(data.clone()), data.elements.known(), &[], span, origin.clone())?;
        }
        Ok(())
    }
    pub(super) fn complete_application_elements(
        &mut self, data: &DataReference, elements: Option<&returns::Returned>, snapshots: &[&Value], span: Span,
        origin: Arc<GeneratedOrigin>,
    ) -> Result<()> {
        let Some(elements)=elements else{return Ok(());};
        if data.root.ty.components[0].0 != Scalar::U32 { return Ok(()); }
        let ty = data.element_layout().1;
        let model = self.returned_storage(elements);
        let mut ranges = model.proof.element_ranges(0, ty).into_iter()
            .map(|range| (range.offset, range)).collect::<BTreeMap<_, _>>();
        let mut candidates = vec![data.length.clone()];
        for &source in model.proof.origins.iter().flatten() {
            if let ValueIdentity::Register(reg) = source && self.registers[reg] == Scalar::U32 {
                candidates.push(Value { ty: Ty::scalar(Scalar::U32), regs: vec![reg],
                    proof: bounds::Proof::default().with_identity(source),
                    uniform: false, literal: false, constant: None });
            }
        }
        for binding in self.env.values() {
            if let Binding::Value(value) = binding {
                for (component, &(scalar, _)) in value.ty.components.iter().enumerate() {
                    if scalar == Scalar::U32 { candidates.push(self.value_component(value, component)); }
                }
            }
            candidates.extend(binding.application_resources().into_iter().map(|resource| resource.length.clone()));
        }
        for value in snapshots {
            for (component, &(scalar, _)) in value.ty.components.iter().enumerate() {
                if scalar == Scalar::U32 { candidates.push(self.value_component(value, component)); }
            }
        }
        let mut parameters: Vec<Value> = Vec::new();
        let mut fields = Vec::new();
        for (component, &(scalar, offset)) in ty.components.iter().enumerate() {
            let mut limits = BTreeSet::new();
            if scalar == Scalar::U32 {
                let domains = model.proof.domains(component);
                let origins = model.component_origins(component);
                for length in &candidates {
                    let sources = length.component_origins(0).into_iter().filter(|id| !matches!(id,
                        ValueIdentity::ElementComponent(_) | ValueIdentity::ElementParent(..)
                            | ValueIdentity::ElementIndex(_) | ValueIdentity::DatasetContent(..))).collect::<Vec<_>>();
                    let strict = Proof::below_length((&origins, &domains), (length.proof.origins.first().map(|row| row.as_slice()).unwrap_or_default(), &length.proof.domains(0)), true)
                        || domains.contains(&IndexDomain::ApplicationData(data.root.identity()))
                            && length.regs == data.length.regs;
                    let same = sources.iter().any(|source| origins.contains(source));
                    let distance = domains.iter().filter_map(|domain| match domain {
                        IndexDomain::Upper(limit, distance) if sources.contains(limit) => Some(*distance),
                        _ => None,
                    }).chain(strict.then_some(1)).chain(same.then_some(0)).max();
                    if let Some(distance) = distance {
                        let parameter = parameters.iter().position(|value| value.regs == length.regs).unwrap_or_else(|| {
                            let index = parameters.len(); parameters.push(length.clone()); index
                        });
                        limits.insert((parameter, distance));
                    }
                }
            }
            let range = ranges.remove(&offset);
            let known_bits = range.as_ref().map_or((0,0), |range| range.known_bits);
            let intervals = range.map(|range| range.intervals);
            if intervals.is_some() || !limits.is_empty() {
                fields.push(crate::application::ElementCompletion {
                    offset, known_bits,
                    intervals: intervals.unwrap_or_else(|| vec![(0, scalar.bit_mask())]).into_iter()
                        .map(|(lower, upper)| crate::application::CompletionInterval { lower, upper }).collect(),
                    limits: limits.into_iter()
                        .map(|(parameter, distance)| crate::application::CompletionLimit { parameter, distance }).collect(),
                });
            }
        }
        if fields.is_empty() { return Ok(()); }
        let completions = &mut self.functions.resources.completions;
        let index = completions.iter().position(|item| *item == fields).unwrap_or_else(|| {
            let index = completions.len(); completions.push(fields); index
        });
        let frame = self.application_frame(span)?;
        let offset = self.application_reference_offset(data);
        let mut arguments = vec![argument(frame), argument(data.root.clone()), argument(offset)];
        arguments.extend(parameters.into_iter().map(argument));
        self.code.push(Inst::generated(runtime_call(&format!("complete_{index}"), arguments,
            None, Vec::new(), None, None).kind, origin));
        Ok(())
    }
    pub(super) async fn retire_application_elements(&mut self, data: &DataReference, span: Span) -> Result<()> {
        let ty = data.element_layout().1;
        let mut ended = unsafe { self.world.call(self.unknown_element_model(ty, (&data.residency, &data.projection))).await }?;
        ended.restrict_owned(&owned_presence::Presence::None);
        unsafe { self.world.call(self.apply_application_dataset_model(data, ElementFacts::Known(ended))).await }?;
        unsafe { self.world.call(self.cleanup_group(Vec::new(), async |builder| unsafe { builder.world.call(builder.drop_application_elements(data, &view::Borrow::default(), span)).await })).await }
    }

    pub(super) async fn drop_task_completion_dataset(
        &mut self, ty: &Ty, descriptor: &[Reg], guards: &[owned_presence::Presence], span: Span,
    ) -> Result<()> {
        let root = self.application_root(descriptor[0]);
        let residency = residency::Residency::cpu();
        let mut model = unsafe { self.world.call(self.unknown_element_model(ty, (&residency, &[]))).await }?;
        owned_borrows::each_data(&mut model, &mut Vec::new(), &mut |data, _| data.residency = residency.clone());
        outputs::apply_ownership(&mut model, ty, 0, guards);
        let data = DataReference::direct(Box::new(DataPayload {
            root, place: None, initialization: None, ty: ty.clone(),
            length: self.application_root(descriptor[1]), ownership: Ownership::Borrowed,
            access: Access::InOut, count: None, residency,
            layout: DataLayout::Parameter {
                parameter: 0, stride: self.application_root(descriptor[2]), offset: self.application_root(descriptor[3]),
            },
            elements: ElementFacts::Known(model), prefixes: prefix::Fields::default(),
        }));
        unsafe { self.world.call(self.drop_application_elements_with(&data, span, async |builder, data, place| {
            let mut element = unsafe { builder.world.call(builder.materialize_element(data, None, &place)).await }?;
            owned_borrows::set_storage(&mut element, place.clone());
            unsafe { builder.world.call(builder.drop_owned_tree_with(element, &view::Borrow::default(), span, Self::drop_task_owned_dataset)).await }?;
            let status = builder.reg(Scalar::U64);
            builder.emit(InstKind::LoadLocal(status, builder.pending_error.unwrap().slot()));
            let arguments = builder.error_position_arguments(&place, status, span)?;
            builder.emit(runtime_call("error_consume", arguments, None, Vec::new(), None, None).kind);
            Ok(())
        })).await }
    }

    pub(super) async fn application_resource_storage(&self,input:&Data,resource:&view::Borrow)->Result<Option<Vec<(effects::StorageWrite,Ty,DataLayout)>>> {unsafe { self.world.call(ApplicationLoads(self).resource_storage(input,resource)).await }}
    pub(super) fn application_element(data: &Data, index: &Value, range: (u32, u32)) -> Place {
        Self::projected_application_element(data, index, range, &data.ty, 0, vec![data.root.identity()])
    }

    fn projected_application_element(data: &Data, index: &Value, index_range: (u32, u32),
        ty: &Ty, field: u32, sources: Vec<ValueIdentity>) -> Place {
        let position = ownership::ApplicationIndex::of(index);
        let index_value = match position {
            ownership::ApplicationIndex::Constant(at) => bounds::Operand::Constant(Scalar::U32, Bits::from(at)),
            ownership::ApplicationIndex::Value(id, _) => bounds::Operand::Value(id),
        };
        Place::ApplicationElement {
            ty: ty.clone(),
            handle: data.root.regs[0],
            identity: data.root.identity(),
            sources,
            resource: view::resource_borrow(data),
            initialization: data.initialization.clone().map(|scope| (scope, position)),
            index: index.regs[0],
            index_value,
            index_expression: index.proof.index_expression(),
            parent: data.place.clone().map(Box::new),
            element_layout: address::Layout::of(&data.ty),
            index_range,
            stride: application_data_stride(data),
            words: projected_application_words(ty, field),
            access: data.access,
        }
    }

    pub(super) async fn application_index(&mut self, data: DataReference, index: &Expr) -> Result<Option<Place>> {
        let mut step = ApplicationIndexStep::Start;
        let mut facts = ApplicationIndexFacts::default();
        let mut held = None;
        let mut evaluated = None;
        let mut value = None;
        let mut calculation = None;
        let span = index.span();
        loop {
            step = unsafe { application_index_step(step, facts) };
            match step {
                ApplicationIndexStep::Cpu => self.application_cpu(&data, span)?,
                ApplicationIndexStep::Hold => held = Some(self.hold_binding(Binding::DataReference(data.clone()))),
                ApplicationIndexStep::Evaluate => {
                    evaluated = Some(unsafe { self.world.call(self.expr(index)).await });
                }
                ApplicationIndexStep::Release => {
                    self.env.remove(&held.take().unwrap());
                    value = evaluated.take().unwrap()?;
                    facts.present = u32::from(value.is_some());
                }
                ApplicationIndexStep::Validate => self.require_same(
                    &Ty::scalar(Scalar::U32), &value.as_ref().unwrap().ty, span,
                )?,
                ApplicationIndexStep::Bounds => {
                    if !self.index_in(value.as_ref().unwrap(), IndexDomain::ApplicationData(data.root.identity()),
                        data.length.minimum(), None) {
                        return self.fail(span, "B137", "dataset 索引需要由本资源的长度条件或有界游标证明");
                    }
                }
                ApplicationIndexStep::ElementKind => facts.owns = u32::from(data.element_layout().1.owns_resources()),
                ApplicationIndexStep::Observe => {
                    self.observe_bounds(&data.length);
                    self.observe_bounds(value.as_ref().unwrap());
                }
                ApplicationIndexStep::Expression => {
                    facts.expression = u32::from(value.as_ref().unwrap().proof.index_expression().is_some());
                }
                ApplicationIndexStep::Normalize => {
                    let value = value.as_mut().unwrap();
                    let scope = self.path_proof(&value.ty, bounds::Proof::capture(value));
                    let identity = scope.origins.first().into_iter().flatten().copied()
                        .fold(value.identity(), std::cmp::min);
                    value.proof = std::mem::take(&mut value.proof).with_identity(identity);
                    calculation = self.normalized_element_index(value);
                }
                ApplicationIndexStep::Place => {
                    let value = value.as_ref().unwrap();
                    let mut place = data.element(value, (value.minimum(), value.maximum()));
                    let Place::ApplicationElement { index_expression, .. } = &mut place else { unreachable!() };
                    *index_expression = calculation;
                    return Ok(Some(place));
                }
                ApplicationIndexStep::End => return Ok(None),
                ApplicationIndexStep::Start => unreachable!(),
            }
        }
    }
    fn application_cpu_source(&mut self,identity:ValueIdentity,span:Span)->Result<()> {
        if let Some(data) = self
            .env
            .values()
            .find_map(|binding| match binding {
                Binding::ApplicationData(data)
                    if data.root.proof.known_identity(0) == Some(identity)
                        && data.ownership != Ownership::Moved =>
                {
                    Some(data)
                }
                _ => None,
            })
            .cloned()
        {
            self.application_cpu(&data, span)?;
        }
        Ok(())
    }
    fn application_root_address(&mut self, root: Reg, identity: ValueIdentity, span: Span) -> Result<[Reg; 2]> {
        let direct = u32::from(self.registers[root] == Scalar::U64);
        let mut state = DatasetAccessEmission {
            ir: DatasetAddressEmission::new(self), handle: root, identity, span,
            components: None::<std::iter::Empty<(Scalar, u32)>>, status: Ok(()),
        };
        let address = unsafe { generate_dataset_root(root, direct, state.host()) };
        state.status?;
        Ok(address.registers)
    }

    pub(super) fn application_address(&mut self, handle: Reg, identity: ValueIdentity,
        offset: Value, bytes: u32, stride: Value, count: Value, span: Span) -> Result<[Reg; 2]> {
        self.emit_application_address(handle, identity, argument(offset), bytes, argument(stride), argument(count), span)
    }

    fn emit_application_address(&mut self, handle: Reg, identity: ValueIdentity, offset: CallArgument,
        bytes: u32, stride: CallArgument, count: CallArgument, span: Span) -> Result<[Reg; 2]> {
        self.application_cpu_source(identity,span)?;
        let handle = CallArgument::Value {
            #[cfg(feature = "compiler")] origin: None,
            dataset_borrow: None, ty: Ty::scalar(Scalar::U32), values: vec![handle],
        };
        let origin = Arc::new(GeneratedOrigin {
            reason: GenerationReason::DatasetAddress,
            trigger: self.source_site.clone().map(GenerationAnchor::Syntax),
        });
        let bytes = self.constant_with_origin(Scalar::U32, Bits::from(bytes), Some(origin.clone()));
        let frame = self.application_frame(span)?;
        let address = [self.reg(Scalar::U32), self.reg(Scalar::U32)];
        self.code.push(Inst::generated(runtime_call("address",
            vec![argument(frame), handle, offset, argument(bytes), stride, count],
            Some(pointer_type()), address.to_vec(), None, None).kind, origin));
        Ok(address)
    }

    pub(super) fn require_application_reference_initialized(&mut self,data:&DataReference,span:Span)->Result<()>{
        let(offset,ty)=data.element_layout();
        if !ty.components.iter().all(|(_,word)|self.application_field_initialized(&data.data,offset+word))
            && !self.defer_position_initialization(ty.components.iter().map(|(_,word)|data.data.initialization.as_ref().unwrap().application_word(None,offset+word)).collect(),"B142",span)? {
            return self.fail(span,"B142","读取了尚未完整初始化的数据集字段");
        }
        Ok(())
    }
    fn application_reference_fields(&mut self, data: &DataReference, with_stride: bool) -> (Option<Value>, Value) {
        let (stride, offset) = match &data.data.layout {
            DataLayout::Declared => (None, None),
            DataLayout::Parameter { stride, offset, .. } => (Some(stride), Some(offset)),
        };
        let input = DatasetFieldInput {
            stride: stride.map_or(0, |value| value.regs[0]),
            offset: offset.map_or(0, |value| value.regs[0]),
            size: data.data.ty.size,
            alignment: data.data.ty.align,
            field: data.element_layout().0,
            projected: u32::from(offset.is_some()),
            with_stride: u32::from(with_stride),
        };
        let mut state = DatasetAddressEmission::new(self);
        let ir = DatasetAddressIr {
            context: ptr::from_mut(&mut state).cast(), emit: DatasetAddressEmission::offset_instruction,
        };
        let fields = unsafe { generate_dataset_fields(input, ir) };
        (with_stride.then(|| fields.stride.value(stride)), fields.offset.value(offset))
    }

    fn application_reference_offset(&mut self, data: &DataReference) -> Value {
        self.application_reference_fields(data, false).1
    }

    pub(super) fn application_reference_layout(&mut self, data: &DataReference) -> (Value, Value) {
        let (stride, offset) = self.application_reference_fields(data, true);
        (stride.unwrap(), offset)
    }

    pub(super) fn domain_dataset_parameter_type() -> Ty {
        unsafe { dataset_descriptor_abi(0, 0, 1) }.ty()
    }

    fn application_domain_argument(&mut self, data: &DataReference) -> CallArgument {
        let offset = self.application_reference_offset(data);
        let registers = unsafe { generate_dataset_domain(data.root.regs[0], offset.regs[0]) }.registers;
        CallArgument::Value {
            #[cfg(feature = "compiler")] origin: None,
            dataset_borrow: None, ty: Self::domain_dataset_parameter_type(), values: registers.to_vec(),
        }
    }

    pub(super) fn borrowed_dataset_parameter_type(access: Access, execution: crate::frontend::Requirement) -> Ty {
        unsafe { dataset_descriptor_abi(access as u32, u32::from(execution == crate::frontend::Requirement::Invocation), 0) }.ty()
    }

    pub(super) fn application_reference_value(&mut self, data: &DataReference, ty: Ty, span: Span) -> Result<Value> {
        let (mut stride, offset) = self.application_reference_layout(data);
        let input = DatasetDescriptorInput {
            root: data.root.regs[0], length: data.length.regs[0], stride: stride.regs[0], offset: offset.regs[0],
            root_wide: u32::from(data.root.ty.components[0].0 == Scalar::U64),
            stride_wide: u32::from(stride.ty.components[0].0 == Scalar::U64),
            needs_root_wide: u32::from(ty.components[0].0 == Scalar::U64),
            needs_stride_wide: u32::from(ty.components[2].0 == Scalar::U64),
        };
        let mut state = DatasetDescriptorEmission { ir: DatasetAddressEmission::new(self), data, span, status: Ok(()) };
        let ir = DatasetAddressIr {
            context: ptr::from_mut(&mut state).cast(), emit: DatasetDescriptorEmission::instruction,
        };
        let descriptor = unsafe { generate_dataset_descriptor(input, ir, DatasetDescriptorEmission::storage_root) };
        state.status?;
        let registers = descriptor.registers;
        let mut root = if registers[0] == data.root.regs[0] { data.root.clone() } else {
            Value { ty: Ty::scalar(Scalar::U64), regs: vec![registers[0]], proof: bounds::Proof::default(),
                literal: false, uniform: false, constant: None }
        };
        if registers[2] != stride.regs[0] {
            stride.ty = Ty::scalar(Scalar::U64);
            stride.regs[0] = registers[2];
            stride.literal = false;
        }
        root.proof.set_view_borrow(0, view::Borrow::projection(self.data_value_borrow(&data.data), data.projection.clone()));
        let mut proof = bounds::Proof::default();
        for value in [&root, &data.length, &stride, &offset] { proof.append(value); }
        Ok(Value { ty, regs: registers.to_vec(), proof, literal: false, uniform: false, constant: None })
    }

    pub(super) fn application_stride_parts(&mut self, stride: &Value) -> [Reg; 2] {
        let mut state = DatasetAddressEmission::new(self);
        let ir = DatasetAddressIr {
            context: ptr::from_mut(&mut state).cast(), emit: DatasetAddressEmission::offset_instruction,
        };
        unsafe { generate_dataset_stride_words(stride.regs[0], ir) }.registers
    }

    pub(super) fn offset_application_address(&mut self, address: [Reg; 2], index: Reg, stride: Reg, offset: Reg) -> [Reg; 2] {
        let mut state = DatasetAddressEmission::new(self);
        let ir = DatasetAddressIr {
            context: ptr::from_mut(&mut state).cast(), emit: DatasetAddressEmission::offset_instruction,
        };
        unsafe { generate_dataset_offset(DatasetAddressRegisters { registers: address }, index, stride, offset, ir) }.registers
    }

    fn application_memory_input(&self, handle: Reg, index: Reg, stride: DataStride,
        write: bool, relative: Option<Reg>) -> DatasetMemoryInput {
        let (projected, declared_stride, stride, field) = match stride {
            DataStride::Declared(step) => (0, step, 0, 0),
            DataStride::Parameter { stride, offset } => (1, 0, stride, offset),
        };
        DatasetMemoryInput {
            handle, row: index, relative: relative.unwrap_or(0), stride, field, declared_stride,
            direct: u32::from(self.registers[handle] == Scalar::U64), write: u32::from(write),
            projected, indexed: u32::from(relative.is_some()),
        }
    }

    pub(super) fn application_memory(&mut self, handle: Reg, identity: ValueIdentity, index: Reg,
        stride: DataStride, write: bool, relative: Option<Reg>, components: impl IntoIterator<Item = (Scalar, u32)>,
        span: Span) -> Result<([Reg; 2], Reg, u32)> {
        let input = self.application_memory_input(handle, index, stride, write, relative);
        let mut state = DatasetAccessEmission {
            ir: DatasetAddressEmission::new(self), handle, identity, span,
            components: Some(components.into_iter()), status: Ok(()),
        };
        let target = state.memory(input);
        state.status?;
        assert!(target.valid != 0, "dataset write address requires a component");
        Ok((target.registers, target.index, target.stride))
    }

    pub(super) fn application_projection_address(&mut self,data:&DataReference,span:Span)->Result<[Reg;2]>{
        let address=self.application_root_address(data.root.regs[0],data.root.identity(),span)?;
        let(_,offset)=self.application_reference_layout(data);
        let origin = Arc::new(GeneratedOrigin {
            reason: GenerationReason::DatasetProjectionAddress,
            trigger: self.source_site.clone().map(GenerationAnchor::Syntax),
        });
        let zero=self.constant_with_origin(Scalar::U32,0,Some(origin)).regs[0];
        Ok(self.offset_application_address(address,zero,zero,offset.regs[0]))
    }
    pub(super) fn read_application_place(&mut self, ty: &Ty, handle: Reg, identity: ValueIdentity,
        index: Reg, stride: DataStride, words: &[u32], span: Span,
        element_read_origin: Option<Arc<GeneratedOrigin>>) -> Result<Value> {
        let input = self.application_memory_input(handle, index, stride, false, None);
        let extent = DatasetIoExtent { fields: ty.components.len(), words: words.len(), values: 0 };
        let values = DatasetElementValues::Load(ty, Vec::with_capacity(extent.fields.min(extent.words)));
        let mut state = DatasetElementEmission::new(self, handle, identity, span, values, element_read_origin);
        let host = DatasetLoadHost { address_host: state.host(), load: DatasetElementEmission::load };
        unsafe { generate_application_loads(input, words.as_ptr(), extent, host); }
        state.access.status?;
        let DatasetElementValues::Load(_, regs) = state.values else { unreachable!() };
        Ok(Value { proof: bounds::Proof::default(), literal: false, ty: ty.clone(), regs, uniform: false, constant: None })
    }

    pub(super) fn write_application_place(&mut self, handle: Reg, identity: ValueIdentity,
        index: Reg, stride: DataStride, words: &[u32], value: Value, span: Span,
        generation: Option<Arc<GeneratedOrigin>>) -> Result<()> {
        let input = self.application_memory_input(handle, index, stride, true, None);
        let extent = DatasetIoExtent { fields: value.ty.components.len(), words: words.len(), values: value.regs.len() };
        let values = DatasetElementValues::Store(&value, BTreeSet::new());
        let mut state = DatasetElementEmission::new(self, handle, identity, span, values, generation);
        let host = DatasetStoreHost {
            address_host: state.host(), field_width: DatasetElementEmission::field_width,
            mark_word: DatasetElementEmission::mark_word, zero: DatasetElementEmission::zero,
            store: DatasetElementEmission::store,
        };
        let result = unsafe { generate_application_stores(input, words.as_ptr(), extent, host) };
        state.access.status?;
        match result {
            DatasetStoreResult::Complete => Ok(()),
            DatasetStoreResult::Duplicate => self.fail(span, "B143", "赋值位置包含重复分量"),
            DatasetStoreResult::Access => unreachable!(),
        }
    }
    fn require_domain_dataset(&mut self, data: &DataReference, access: Access, target: Target, span: Span) -> Result<()> {
        struct Check<'a, 'world> {
            builder: &'a mut Builder<'world>,
            data: &'a DataReference,
            target: Target,
            span: Span,
            initialization: Result<()>,
        }

        unsafe extern "C" fn resident(context: *mut c_void) -> u32 {
            let state = unsafe { &mut *context.cast::<Check<'_, '_>>() };
            let path = state.builder.residency_path();
            u32::from(state.builder.residency.require(&state.data.residency, state.target,
                state.builder.scope.source(), state.span, &path))
        }

        unsafe extern "C" fn initialized(context: *mut c_void) -> u32 {
            let state = unsafe { &mut *context.cast::<Check<'_, '_>>() };
            state.initialization = state.builder.require_application_reference_initialized(state.data, state.span);
            u32::from(state.initialization.is_ok())
        }

        let mut state = Check { builder: self, data, target, span, initialization: Ok(()) };
        let host = ApplicationDatasetHost { context: ptr::from_mut(&mut state).cast(), resident, initialized };
        match unsafe { check_application_dataset(data.access, access, host) } {
            ApplicationDatasetCheck::Complete => Ok(()),
            ApplicationDatasetCheck::Access => self.fail(span, "B227", "dataset借用的访问模式不能转换为被调参数权限"),
            ApplicationDatasetCheck::Residency => self.fail(span, "B266", "实际存储与调用位置不一致；先显式 upload／download"),
            ApplicationDatasetCheck::Initialization => state.initialization,
        }
    }

    fn require_domain_input_contract(
        &self, declaration: bool, interface: &crate::check::compiled_contract::domain::Interface,
        data: &[DataReference], arguments: &[DomainCallArgument], span: Span,
    ) -> Result<()> {
        struct Check<'a, 'world> {
            builder: &'a Builder<'world>,
            interface: &'a crate::check::compiled_contract::domain::Interface,
            data: &'a [DataReference],
            arguments: &'a [DomainCallArgument],
            span: Span,
            types: Result<()>,
        }

        unsafe extern "C" fn same_length(context: *const c_void, index: usize) -> u32 {
            let state = unsafe { &*context.cast::<Check<'_, '_>>() };
            let (left, right) = state.interface.length_requirements[index];
            u32::from(state.builder.lengths_equal(&state.data[left].length, &state.data[right].length))
        }

        unsafe extern "C" fn buffer(context: *const c_void, binding: usize) -> ApplicationBufferInput {
            let state = unsafe { &*context.cast::<Check<'_, '_>>() };
            let required = &state.interface.buffers[binding];
            let actual = &state.data[binding];
            ApplicationBufferInput {
                required_type: ptr::from_ref(&required.ty), actual_type: ptr::from_ref(actual.element_layout().1),
                required_count: required.count.into(), actual_count: actual.count.into(),
            }
        }

        unsafe extern "C" fn actual_uniform(context: *const c_void, index: usize) -> *const Ty {
            let state = unsafe { &*context.cast::<Check<'_, '_>>() };
            match &state.arguments[index] {
                DomainCallArgument::Uniform(value) => ptr::from_ref(&value.ty),
                _ => ptr::null(),
            }
        }

        unsafe extern "C" fn required_uniform(context: *const c_void, index: usize) -> *const Ty {
            let state = unsafe { &*context.cast::<Check<'_, '_>>() };
            ptr::from_ref(&state.interface.uniforms[index].ty)
        }

        unsafe extern "C" fn same_type(context: *mut c_void, required: *const Ty, actual: *const Ty) -> u32 {
            let state = unsafe { &mut *context.cast::<Check<'_, '_>>() };
            state.types = state.builder.require_same(unsafe { &*required }, unsafe { &*actual }, state.span);
            u32::from(state.types.is_ok())
        }

        let counts = ApplicationInputCounts {
            lengths: if declaration { interface.length_requirements.len() } else { 0 },
            buffers: data.len().min(interface.buffers.len()),
            arguments: arguments.len(),
            uniforms: interface.uniforms.len(),
        };
        let mut state = Check { builder: self, interface, data, arguments, span, types: Ok(()) };
        let host = ApplicationInputsHost { context: ptr::from_mut(&mut state).cast(),
            same_length, buffer, actual_uniform, required_uniform, same_type };
        match unsafe { check_application_inputs(counts, host) } {
            ApplicationInputCheck::Complete => Ok(()),
            ApplicationInputCheck::Length => self.fail(span, "B226", "整域调用前未证明same_length数据集长度关系"),
            ApplicationInputCheck::Type => state.types,
            ApplicationInputCheck::Shape => self.fail(span, "B167", "调用方没有交付函数需要的数据形状"),
        }
    }

    pub(super) async fn application_execute(
        &mut self,
        input: DomainInput<'_>,
        prepared: Vec<Argument>,
        target: Target,
        span: Span,
    ) -> Result<Option<returns::Returned>> {
        let frame = self.application_frame(span)?;
        let callee = &input.owner().definition;
        let bound_parameters=unsafe { self.world.call(input.parameters(self.world)).await }?;
        if input.target() != Target::Compute && input.target() != target {
            return self.fail(span, "B266", "函数声明的目标能力与本次调用位置不一致");
        }
        use function_inputs::Parameter;
        let mut data = Vec::new();
        let mut held = Vec::new();
        let mut arguments = Vec::with_capacity(prepared.len());
        for (index, (parameter, value)) in bound_parameters.iter().zip(prepared).enumerate() {
            let form = match input {
                DomainInput::Declaration { signature: Some(signature), .. } => signature.bindings[index].form,
                _ => function_inputs::parameter_form(parameter),
            };
            let argument = match form {
                Parameter::Dataset => {
                    let value = match value {
                        Argument::ApplicationData(data) => DataReference::direct(data),
                        Argument::BorrowedData(reference) => {
                            reference
                        }
                        Argument::Scoped { value:returns::Returned::Dataset(data), owner } => {
                            held.push(owner);
                            DataReference::direct(data)
                        }
                        _ => return self.fail(span, "B224", "整域调用需要当前应用持有的实际 dataset"),
                    };
                    self.require_domain_dataset(&value, parameter.access, target, span)?;
                    let slot = data.len();
                    data.push(value);
                    DomainCallArgument::Dataset(slot)
                }
                Parameter::Texture => {
                    let Argument::Texture(resource) = value else {
                        return self.fail(span, "B239", "整域纹理参数需要实际只读纹理资源");
                    };
                    unsafe { self.world.call(self.texture_parameter(parameter, &resource,(&callee.source,&callee.module,&callee.imports),span)).await }?;
                    let address = self.reg(Scalar::U64);
                    self.emit(InstKind::TextureBindingAddress { dst: address, texture: resource.source });
                    DomainCallArgument::Texture(CallArgument::Value { origin: None, dataset_borrow: None,
                        ty: Ty::scalar(Scalar::U64), values: vec![address] })
                }
                _ => {
                    let Argument::Value(value) = value else {
                        return self.fail(span, "B266", "当前整域统一参数需要普通值");
                    };
                    DomainCallArgument::Uniform(value)
                }
            };
            arguments.push(argument);
        }
        for value in &data {
            self.application_handle_available(value.root.identity(), span, &[],&self.path)?;
        }
        let interface = unsafe { self.world.call(self.prepare_domain(input, target, &bound_parameters)).await }?;
        self.require_domain_input_contract(matches!(input, DomainInput::Declaration { .. }),
            &interface, &data, &arguments, span)?;
        if let DomainInput::Declaration { .. } = input {
            let required = &interface.element_requirements;
            let mut cursor = 0;
            loop {
                let step = prefix::application_element_step(required, cursor, &data, application_element_source);
                if step.present == 0 {
                    break;
                }
                cursor = step.next;
                let source = &data[step.binding];
                let shallow;
                let elements = match source.elements.known() {
                    Some(elements) => elements,
                    None => {
                        shallow = unsafe { self.world.call(self.unknown_element_model(
                            &source.ty, (&source.residency, &[]),
                        )).await }?;
                        &shallow
                    }
                };
                let model = self.returned_storage(elements);
                let value = self.value_component(&model, step.component);
                let proven = prefix::application_element_proven(required, cursor - 1, &value.proof, |target| {
                    let target = &data[target];
                    self.index_in(&value, IndexDomain::ApplicationData(target.root.identity()), target.length.minimum(), None)
                });
                if !proven {
                    return self.fail(span, "B226", "整域调用前尚未证明共同字段输入前提");
                }
            }
        }
        let mut write_effects = Vec::new();
        for (&binding, written) in &interface.write_regions {
            let reference = &data[binding];
            let ty = &interface.buffers[binding].ty;
            let DomainWriteProjection { components, words, parts } =
                DomainWriteProjection::new(&ty.components, written, reference.element_layout().0);
            let words: Arc<[u32]> = words.into();
            if !words.is_empty() {
                let origin = address::Origin {
                    root: address::Root::Resource { borrow: view::resource_borrow(&reference.data), index: None },
                    base: address::Layout::of(&reference.data.ty),
                    layout: address::Layout {
                        size: ty.size, align: ty.align,
                        parts: parts.into(),
                    },
                    words: words.clone(),
                    positions: Default::default(),
                    writable: reference.access.writes(),
                    initialized: vec![false; words.len()].into(),
                };
                write_effects.push(origin.normalize());
            }
            let output = interface.elements.get(&binding).map(|proof| {
                proof.selected_element_facts(&components, ty.components.len(), |target| {
                    let target = &data[target];
                    let mut bound = bounds::Proof::default();
                    bound.mark_domain(0, IndexDomain::ApplicationData(target.root.identity()));
                    bound.mark_domain(0, IndexDomain::Fixed(target.length.maximum()));
                    for identity in target.length.component_origins(0) {
                        bound.mark_domain(0, IndexDomain::Upper(identity, 1));
                    }
                    bound
                })
            });
            let update = match &output {
                Some(proof) => ElementUpdate::WholeFacts(proof),
                None => ElementUpdate::Unknown,
            };
            unsafe { self.world.call(self.update_application_contents(reference, &words, update)).await }?;
        }
        self.initialize_application_domain(&interface, &data);
        let mut physical = Vec::with_capacity(arguments.len() + 1);
        physical.push(argument(frame));
        physical.extend(arguments.into_iter().map(|prepared| match prepared {
            DomainCallArgument::Dataset(slot) => self.application_domain_argument(&data[slot]),
            DomainCallArgument::Uniform(value) => argument(value),
            DomainCallArgument::Texture(value) => value,
        }));
        let memory_use = (!write_effects.is_empty()).then_some(self.view_model.uses.len());
        if let Some(first) = memory_use {
            for borrow in write_effects {
                self.check_view_requirement(view::Requirement::Memory {
                    target: address::MemoryTarget::Call(first),
                    borrow, access: Some(Access::Write), written: None,
                    snapshots: None, span, address_fields: Arc::from([]),
                })?;
            }
        }
        self.call_domain(input.name(), target, physical, memory_use);
        for batch in prefix::application_guarantees(&data, &interface.prefix_guarantees) {
            let facts = batch.facts.into_iter().map(|(word, domain)| (word, prefix::domain(&data[domain])))
                .collect::<Vec<_>>();
            let facts = facts.iter().map(|(word, fact)| (*word, fact));
            unsafe { self.world.call(self.apply_application_prefixes(&data[batch.binding], facts)).await }?;
        }
        for name in held {
            unsafe { self.world.call(self.finish_scoped_argument(&name, span)).await }?;
        }
        Ok(Some(returns::Returned::Unit))
    }
    #[inline(never)]
    pub(super) async fn application_parallel(&mut self, statement: &Stmt, element:&str, domain:&ParallelDomain, body:&Block) -> Result<()> {
        if !self.application_entry() {
            return self.fail(
                statement.span(),
                "B131",
                "并行域由主流程或整域函数发起；元素实例中的嵌套域尚未实现",
            );
        }
        let mut params = Vec::new();
        let mut args = Vec::new();
        let mut uniform_ranges = Vec::new();
        for name in captured_names(statement) {
            let Some(binding) = self.env.get(name) else {
                continue;
            };
            let (ty, access, arg) = if matches!(binding, Binding::ApplicationData(_) | Binding::DataReference(_)) {
                let data = unsafe { self.world.call(self.application_named_reference(name, statement.span())).await }?.unwrap();
                let access = if data.access == Access::Atomic {
                    Access::Atomic
                } else if data.access == Access::Read {
                    Access::Read
                } else if self.application_initialized(&data) {
                    Access::InOut
                } else {
                    Access::Write
                };
                let mut ty = data.element_layout().1.syntax();
                ty.dataset = true;
                ty.count = data.count.map(Shape::Literal);
                (ty, access, Argument::BorrowedData(data))
            } else {
                let value = unsafe { self.world.call(self.name_expr(name, statement.span())).await }?;
                if value.ty.is_numeric() {
                    let ranges = captured_uniform_ranges(&value, &self.path);
                    if !ranges.is_empty() { uniform_ranges.push((params.len(), ranges)); }
                }
                (value.ty.syntax(), Access::Value, Argument::Value(value))
            };
            params.push(Param {
                name: name.to_owned(),
                ty,
                access,
                span: statement.span(),
            });
            args.push(arg);
        }
        self.check_argument_aliases(|index|(params[index].access,params[index].ty.dataset), &args, |_| statement.span())?;
        // 生成域按实际 dataset 的捕获顺序编号。
        let captured = args.iter().zip(&params).filter_map(|(argument, parameter)| {
            match argument { Argument::BorrowedData(data) => Some((parameter.access, data)), _ => None }
        }).collect::<Vec<_>>();
        let prefix_requirements = prefix::captured_requirements(&captured, &self.path);

        let mut lengths = CapturedLengths { builder: self, datasets: &captured, output: Vec::new() };
        let length_host = CapturedLengthHost { same: CapturedLengths::same, emit: CapturedLengths::emit };
        unsafe { collect_captured_lengths(ptr::from_mut(&mut lengths).cast(), captured.len(), length_host) };
        let length_requirements = lengths.output;
        let mut element_inputs = Vec::new();
        for (binding, (access, source)) in captured.iter().enumerate() {
            if unsafe { capture_elements_from(*access) } == 0 { continue; }
            let materialized;
            let elements = match source.elements.known() {
                Some(model) => model,
                None => {
                    materialized = unsafe { self.world.call(self.element_model(
                        &source.ty, &source.elements, (&source.residency, &[]), statement.span(),
                    )).await }?;
                    &materialized
                }
            };
            let storage;
            let model = match elements.view_value() {
                Some(value) => value,
                None => {
                    storage = self.returned_storage(elements);
                    &storage
                }
            };
            prefix::captured_elements(
                &source.data.ty, source.element_layout(), binding, captured.len(), model,
                |component, target, upper| {
                    let data = captured[target].1;
                    let length = std::iter::once_with(|| (
                        Cow::Owned(data.length.component_origins(0).to_vec()),
                        data.length.proof.domains(0),
                    ));
                    self.index_known(model, component, IndexDomain::ApplicationData(data.root.identity()),
                        data.length.minimum(), || upper, length)
                },
                &mut element_inputs,
            );
        }
        let element_inputs = prefix::canonical_elements(element_inputs);
        let name = format!(
            "{}@parallel{}:{}",
            self.calls.last().unwrap(),
            statement.span().start,
            self.functions.units.len()
        );
        let owner=self.scope.function().unwrap().clone();
        let parameters=Arc::<[Param]>::from(params);
        let site=self.source_at(statement.span(),SourceSyntax::Statement);
        unsafe { self.world.call(self.application_execute(
            DomainInput::Parallel{owner:&owner,name:&name,parameters:&parameters,
                length_requirements:&length_requirements,prefix_requirements:&prefix_requirements,
                element_requirements:&element_inputs,uniform_ranges:&uniform_ranges,
                statement,element,domain,body,site:&site},
            args,Target::Cpu,statement.span(),
        )).await }?;
        Ok(())
    }
    pub(super) fn application_cpu(&mut self, data: &Data, span: Span) -> Result<()> {
        let path=self.residency_path();
        if !self
            .residency
            .require(&data.residency, Target::Cpu, self.scope.source(), span,&path)
        {
            return self.fail(
                span,
                "B266",
                "CPU 访问需要 CPU 存储；先显式 download，条件分支也须统一存储位置",
            );
        }
        Ok(())
    }
    pub(super) async fn application_transfer(
        &mut self,
        name: &str,
        args: &Expressions,
        span: Span,
    ) -> Result<Option<Value>> {
        self.application_frame(span)?;
        if args.len() != 1 {
            return self.fail(span, "B266", "upload／download 需要一个拥有的 dataset 名称");
        }
        let Some(data) = unsafe { self.world.call(self.application_reference(&args.at(0))).await }? else {
            return self.fail(span, "B266", "upload／download 需要应用拥有的 dataset");
        };
        if data.ownership != Ownership::Owned {
            return self.fail(
                span,
                "B227",
                "只有资源所有者可以转移 CPU／GPU 存储，函数借用不能转移",
            );
        }
        self.view_uses.invocation(span);
        let borrow=unsafe { self.world.call(self.view_uses.all(self,&[])).await }?;self.application_movable(&data,&borrow,span)?;
        let (source, target) = if name == "upload" {
            (Target::Cpu, residency::Residency::gpu())
        } else {
            (Target::Gpu, residency::Residency::cpu())
        };
        let path=self.residency_path();
        if !self
            .residency
            .require(&data.residency, source, self.scope.source(), span,&path)
        {
            return self.fail(
                span,
                "B266",
                "存储位置与传输方向不一致；条件分支须分别完成显式传输",
            );
        }
        let value = data.root.clone();
        let origin = Arc::new(GeneratedOrigin {
            reason: if source == Target::Cpu { GenerationReason::DatasetUpload }
                else { GenerationReason::DatasetDownload },
            trigger: self.source_site.clone().map(GenerationAnchor::Syntax),
        });
        self.application_call(name, vec![value], None, span, Some(origin))?;
        let update = &mut |alias: &mut Data| {
            if alias.ownership != Ownership::Moved
                && alias.root.proof.known_identity(0) == Some(data.root.identity())
            {
                alias.residency = target.clone();
            }
        };
        for binding in self.env.values_mut() {
            match binding {
                Binding::ApplicationData(alias) => update(alias),
                Binding::OwnedValue(owner) => owner.resources_mut(update),
                _ => {}
            }
        }
        Ok(None)
    }
    pub(super) async fn println(&mut self, args: &Expressions, span: Span) -> Result<Option<Value>> {
        unsafe { self.world.call(self.println_value(args.len(),span,args.first().map(|a|a.span()).unwrap_or(span),
            async |builder|unsafe { builder.world.call(builder.expr(&args.at(0))).await })).await }
    }
    pub(super) async fn println_value(&mut self,count:usize,span:Span,argument_span:Span,
        argument:impl std::ops::AsyncFnOnce(&mut Self)->Result<Option<Value>>)->Result<Option<Value>> {
        if self.program.target != Target::Cpu {
            return self.fail(span, "B260", "println 是 CPU 标准输出操作，要求显式 on cpu");
        }
        if count != 1 {
            return self.fail(span, "B261", "println 需要一个整数、f32、f64 或 bool 标量");
        }
        let Some(value) = argument(self).await? else {
            return Ok(None);
        };
        if !value.ty.components.first().is_some_and(|(scalar, _)| value.ty == Ty::scalar(*scalar))
        {
            return self.fail(
                argument_span,
                "B261",
                "println 接受整数、浮点或 bool 标量",
            );
        }
        let dst = self.reg(Scalar::Bool);
        self.emit(InstKind::Print {
            dst,
            value: value.regs[0],
        });
        Ok(Some(Value {
            proof: bounds::Proof::default(),
            literal: false,
            ty: Ty::scalar(Scalar::Bool),
            regs: vec![dst],
            uniform: false,
            constant: None,
        }))
    }
}

unsafe extern "C" {
    #[link_name="bootstrap.function_body::binding_rebound"]
    fn source_binding_rebound(nodes:*const std::ffi::c_void,source:*const std::ffi::c_void,stored:*const std::ffi::c_void,body:crate::syntax::wire::Slice,name:*const u8,length:usize)->u32;
}
pub(super) fn rebound(body:&Block,name:&str)->bool {
    let storage=body.source_view().storage();
    (unsafe {source_binding_rebound(storage.nodes.cast_const(),storage.source.cast_const(),storage.text.cast_const(),body.source_slice(),name.as_ptr(),name.len())})!=0
}

unsafe extern "C" {
    #[link_name = "bootstrap.function_body::application_captures"]
    fn application_captures(
        statement: crate::syntax::wire::SignatureNode,
        context: *mut c_void,
        emit: unsafe extern "C" fn(*mut c_void, crate::syntax::wire::Text),
    );
}

struct CaptureOutput<'a> {
    source: crate::syntax::SourceView<'a>,
    names: Vec<&'a str>,
}

unsafe extern "C" fn captured_name(context: *mut c_void, name: crate::syntax::wire::Text) {
    let output = unsafe { &mut *context.cast::<CaptureOutput<'_>>() };
    output.names.push(output.source.text(name));
}

fn captured_names(statement: &Stmt) -> Vec<&str> {
    let mut output = CaptureOutput { source: statement.source_view(), names: Vec::new() };
    unsafe {
        application_captures(statement.signature_node(), ptr::from_mut(&mut output).cast(), captured_name);
    }
    output.names
}

// 函数出口已要求完整拥有值；局部条件与Place一样不进入模块接口。


// slots与初始化位置属于当前编译调用；实际原生接口只交接已初始化资源。



// Common element metadata belongs to the original logical Data.
type ElementBindings = BTreeMap<ValueIdentity,bounds::Proof>;



pub(super) fn model_data<'a>(model:Option<&'a returns::Returned>,path:&[usize])->Option<&'a Data> {
    match model? {
        returns::Returned::Dataset(data) if path.is_empty()=>Some(data),
        returns::Returned::OwnedValue(value)=>view::owned_data_at(value,path),
        _=>None,
    }
}
pub(super) fn model_data_mut<'a>(model:Option<&'a mut returns::Returned>,path:&[usize])->Option<&'a mut Data> {
    match model? {
        returns::Returned::Dataset(data) if path.is_empty()=>Some(data),
        returns::Returned::OwnedValue(value)=>view::owned_data_at_mut(value,path),
        _=>None,
    }
}
pub(super) fn binding_element_count(binding:&Binding)->usize {
    match binding {
        Binding::ApplicationData(_)|Binding::DataReference(_)=>1,
        Binding::OwnedValue(value)=>view::resource_count(&value.value.ty),
        _=>0,
    }
}
fn binding_element_data<'a>(binding:&'a Binding,resource:usize)->Option<&'a Data> {
    match binding {
        Binding::ApplicationData(data) if resource==0=>Some(data),
        Binding::DataReference(data) if resource==0=>Some(&data.data),
        Binding::OwnedValue(value)=>view::resource_path(&value.value.ty, resource)
            .and_then(|path|view::owned_data_at(value,&path)),
        _=>None,
    }
}
pub(super) fn binding_element_data_mut(binding:&mut Binding,resource:usize)->Option<&mut Data>{
    match binding{
        Binding::ApplicationData(data)if resource==0=>Some(data),
        Binding::DataReference(data)if resource==0=>Some(&mut data.data),
        Binding::OwnedValue(value)=>{let path=view::resource_path(&value.value.ty, resource)?;view::owned_data_at_mut(value,&path)},
        _=>None,
    }
}
pub(super) fn each_binding_data(binding:&mut Binding,visit:&mut impl FnMut(usize,&[usize],&mut Data)) {
    match binding {
        Binding::ApplicationData(data)=>visit(0,&[],data),
        Binding::DataReference(data)=>visit(0,&[],&mut data.data),
        Binding::OwnedValue(value)=>{
            for(resource,path)in view::resource_paths(&value.value.ty).into_iter().enumerate(){
                if let Some(data)=view::owned_data_at_mut(value,&path){visit(resource,&path,data);}
            }
        }
        _=>{},
    }
}
#[repr(C)]
#[derive(Default)]
struct ElementOriginSource {
    identity: *const ValueIdentity,
    component: usize,
    element: u32,
}

#[repr(C)]
struct ElementOriginHost {
    context: *mut std::ffi::c_void,
    row: unsafe extern "C" fn(*mut std::ffi::c_void, usize),
    next: unsafe extern "C" fn(*mut std::ffi::c_void) -> ElementOriginSource,
    keep: unsafe extern "C" fn(*mut std::ffi::c_void, *const ValueIdentity, usize, u32),
    discard: unsafe extern "C" fn(*mut std::ffi::c_void, usize),
}

unsafe extern "C" {
    #[link_name = "bootstrap.source_writes::bind_element_origins"]
    fn b_bind_element_origins(registers: *const Reg, width: usize, writes: *const usize, count: usize,
        host: ElementOriginHost);
}

fn bind_element_origins(bindings: &mut ElementBindings, proof: &bounds::Proof,
    registers: Option<&[Reg]>, components: &[usize],
) {
    struct Input<'a> {
        bindings: &'a mut ElementBindings,
        proof: &'a bounds::Proof,
        registers: Option<&'a [Reg]>,
        row: std::slice::Iter<'a, ValueIdentity>,
        register: Option<ValueIdentity>,
        current: Option<ValueIdentity>,
    }

    unsafe extern "C" fn row(context: *mut std::ffi::c_void, component: usize) {
        let input = unsafe { &mut *context.cast::<Input<'_>>() };
        let origins = input.proof.origins.get(component).map(|row| row.as_slice()).unwrap_or_default();
        input.row = origins.iter();
        input.register = if origins.is_empty() {
            input.registers.map(|registers| ValueIdentity::Register(registers[component]))
        } else {
            None
        };
    }

    unsafe extern "C" fn next(context: *mut std::ffi::c_void) -> ElementOriginSource {
        let input = unsafe { &mut *context.cast::<Input<'_>>() };
        input.current = input.row.next().copied().or_else(|| input.register.take());
        match input.current.as_ref() {
            Some(identity @ ValueIdentity::ElementComponent(component)) => ElementOriginSource {
                identity, component: *component, element: 1,
            },
            Some(identity) => ElementOriginSource { identity, ..Default::default() },
            None => ElementOriginSource::default(),
        }
    }

    unsafe extern "C" fn keep(context: *mut std::ffi::c_void, source: *const ValueIdentity, target: usize, incoming: u32) {
        let source = unsafe { *source };
        let input = unsafe { &mut *context.cast::<Input<'_>>() };
        let identity = if incoming != 0 { ValueIdentity::ElementComponent(target) } else { source };
        input.bindings.entry(source).or_insert_with(|| bounds::Proof::default().with_identity(identity));
    }

    unsafe extern "C" fn discard(context: *mut std::ffi::c_void, component: usize) {
        let input = unsafe { &mut *context.cast::<Input<'_>>() };
        input.bindings.remove(&ValueIdentity::ElementComponent(component));
    }

    let mut input = Input {
        bindings, proof, registers, row: [].iter(), register: None, current: None,
    };
    let host = ElementOriginHost { context: std::ptr::from_mut(&mut input).cast(), row, next, keep, discard };
    let (slots, width) = registers.map_or((ptr::null(), 0), |slots| (slots.as_ptr(), slots.len()));
    unsafe { b_bind_element_origins(slots, width, components.as_ptr(), components.len(), host) };
}

#[derive(Clone, Copy)]
#[repr(u32)]
enum ElementWriteTerm { Parents, Index, Unknown, When }

#[derive(Clone, Copy, PartialEq, Eq)]
#[repr(u32)]
enum ElementWriteCoverage { Partial, Whole, Singleton }

unsafe extern "C" {
    #[link_name = "bootstrap.source_writes::begin_element_write"]
    fn begin_element_write(unique: u32, exact: u32, whole: u32, singleton: u32,
        index: *const c_void, when: *const c_void, context: *mut c_void,
        select: unsafe extern "C" fn(*mut c_void, ElementWriteTerm, *const c_void)) -> ElementWriteCoverage;
    #[link_name = "bootstrap.source_writes::finish_element_write"]
    fn finish_element_write(coverage: ElementWriteCoverage, one: *const c_void,
        when: *const c_void, context: *mut c_void,
        include: unsafe extern "C" fn(*mut c_void, ElementCoverageTerm, *const c_void),
        complete: unsafe extern "C" fn(*const c_void) -> u32) -> u32;
}

unsafe extern "C" fn select_element_write_term<F: FnMut(ElementWriteTerm, *const c_void)>(
    context: *mut c_void, term: ElementWriteTerm, payload: *const c_void,
) {
    unsafe { (&mut *context.cast::<F>())(term, payload) };
}

fn prepare_element_write<F: FnMut(ElementWriteTerm, *const c_void)>(unique: bool, exact: bool, whole: bool,
    singleton: bool, index: *const bounds::Operand, when: *const bounds::Condition,
    mut select: F) -> ElementWriteCoverage {
    unsafe {
        begin_element_write(u32::from(unique), u32::from(exact), u32::from(whole), u32::from(singleton),
            index.cast(), when.cast(), ptr::from_mut(&mut select).cast(),
            select_element_write_term::<F>)
    }
}

#[derive(Clone, Copy)]
#[repr(u32)]
enum ElementCoverageTerm { Length, When }

struct ElementCoverageQuery<'a> {
    condition: bounds::Condition,
    length: &'a Value,
    path: &'a bounds::Clause,
}

unsafe extern "C" fn include_element_coverage(context: *mut c_void, term: ElementCoverageTerm, payload: *const c_void) {
    let query = unsafe { &mut *context.cast::<ElementCoverageQuery<'_>>() };
    let next = match term {
        ElementCoverageTerm::Length => bounds::Condition::comparison(Comparison::Equal,
            query.length, unsafe { &*payload.cast::<Value>() }),
        ElementCoverageTerm::When => unsafe { &*payload.cast::<bounds::Condition>() }.clone(),
    };
    query.condition = query.condition.clone().logical(next, false);
}

unsafe extern "C" fn element_coverage_complete(context: *const c_void) -> u32 {
    let query = unsafe { &*context.cast::<ElementCoverageQuery<'_>>() };
    u32::from(query.condition.truth_in(query.path) == Some(true))
}

#[allow(dead_code)]
#[derive(Clone, Copy, PartialEq, Eq)]
#[repr(u32)]
enum DatasetModelAction { Replace, Project, Merge }

#[allow(dead_code)]
#[derive(Clone, Copy, PartialEq, Eq)]
#[repr(u32)]
enum DatasetWriteNeed {
    Start, Binding, Resource, Scope, Descend, Publish, Commit, Complete, Discard,
}

#[derive(Clone, Copy)]
#[repr(C)]
struct DatasetWriteCursor {
    binding: usize, resource: usize, scope: usize, parent: usize,
    need: DatasetWriteNeed, action: DatasetModelAction, precise: u32,
}

#[derive(Clone, Copy, Default)]
#[repr(C)]
struct DatasetWriteFacts {
    bindings: usize, resources: usize, scopes: usize, parents: usize, projected: usize,
    exact: u32, minimum: u32, maximum: u32, present: u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.source_writes::application_dataset_write_step"]
    fn application_dataset_write_step(previous: DatasetWriteCursor, facts: DatasetWriteFacts) -> DatasetWriteCursor;
}

enum ApplicationWriteResult<'a, I> {
    Prefixes(I),
    Elements(&'a ElementFacts),
}

fn install_element_scope_inputs(bindings: &mut ElementBindings, width: usize) {
    let ordinal = ValueIdentity::ElementIndex(0);
    bindings.insert(ordinal, bounds::Proof::default().with_identity(ordinal));
    for component in 0..width {
        let identity = ValueIdentity::ElementComponent(component);
        bindings.insert(identity, bounds::Proof::default().with_identity(identity));
    }
}

pub(super) fn element_scope_bindings(bindings: &ElementBindings, width: usize, parent_stored: bool) -> ElementBindings {
    fn parent(id: ValueIdentity) -> ValueIdentity {
        match id {
            ValueIdentity::ElementComponent(component) => ValueIdentity::ElementParent(0, component),
            ValueIdentity::ElementParent(depth, component) => ValueIdentity::ElementParent(depth + 1, component),
            ValueIdentity::ElementIndex(depth) => ValueIdentity::ElementIndex(depth + 1),
            other => other,
        }
    }

    let mut out = if parent_stored {
        let shifts = bindings.keys().copied().filter(|id| matches!(id,
            ValueIdentity::ElementComponent(_) | ValueIdentity::ElementParent(..) | ValueIdentity::ElementIndex(_)))
            .map(|id| (id, parent(id))).collect::<bounds::OutputBindings>();
        bindings.iter().map(|(id, proof)| {
            if matches!(id, ValueIdentity::DatasetContent(..)) {
                (*id, proof.clone())
            } else {
                (parent(*id), proof.output_bound(&shifts))
            }
        }).collect()
    } else {
        bindings.clone()
    };
    install_element_scope_inputs(&mut out, width);
    out
}
pub(super) fn element_input_bindings(builder:&mut Builder<'_>,definition:outputs::Contract<'_>,env:&BTreeMap<String,Binding>,paths:&BTreeSet<residency::Input>,declared:Option<&BTreeMap<residency::Input,(usize,usize)>>)->(ElementBindings,view::Borrow) {
    fn collect(builder:&Builder<'_>,data:&Data,parent:view::Borrow,mut bindings:ElementBindings,parameter:usize,resource:usize,next:&mut usize,out:&mut ElementBindings,memory:&mut view::Borrow,reads:bool,input:&residency::Input,paths:&BTreeSet<residency::Input>,declared:Option<&BTreeMap<residency::Input,(usize,usize)>>){
        let identity=match declared{Some(declared)=>declared.get(input).copied(),None=>Some((resource,*next))};
        let model=data.elements.known().unwrap();
        let value=builder.returned_storage(model);let width=value.regs.len();
        for component in 0..width{
            let id=ValueIdentity::ElementComponent(component);
            bindings.insert(id,bounds::Proof::default().with_identity(id));
        }
        builder.bind_element_resource_borrows(data,&parent,&mut bindings);
        let mut proof=bounds::Proof::capture(&value);
        let model_values=proof.scalar_identities().into_iter().filter(|id|matches!(id,ValueIdentity::ElementComponent(_)))
            .map(|id|(id,bounds::Proof::default())).collect();
        let mut references=view_contracts::components(&value.ty);
        for fields in view::resource_paths(&value.ty){if let Some(data)=model_data(Some(model),&fields){
            references.insert(value.regs.iter().position(|reg|*reg==data.root.regs[0]).unwrap());
        }}
        for component in 0..width{
            let borrow=proof.view_borrow(component).at_call(&bindings);
            proof.set_view_borrow(component,borrow.clone());
            let mut input=proof.project(&[component],width);
            if !references.contains(&component){input=input.substitute_values(&model_values);}
            let input={let mut component_proof=input;component_proof.set_view_borrow(0,borrow);component_proof};
            if let Some((resource,start))=identity{out.insert(ValueIdentity::DatasetContent(parameter,resource,start+component),input);}
        }
        if reads{memory.union(&builder.address_contents(&value.ty,&proof));}
        *next+=width;
        for fields in view::resource_paths(&value.ty){
            let mut selected=input.clone();selected.fields.extend(fields.iter().copied().map(residency::Part::Field));selected.fields.push(residency::Part::Elements);
            if paths.contains(&selected){
                let child=model_data(Some(model),&fields).unwrap();
                let nested=element_scope_bindings(&bindings,child.ty.components.len(),true);
                collect(builder,child,view::Borrow::element(parent.clone(),fields,Some(bounds::Operand::Value(ValueIdentity::ElementIndex(0)))),nested,parameter,resource,next,out,memory,reads&&child.length.maximum()!=0,&selected,paths,declared);
            }
        }
    }
    let mut out=ElementBindings::new();let mut memory=view::Borrow::default();
    for(parameter,p)in definition.parameters().enumerate(){
        if let Some(binding)=env.get(p.name()){
            for resource in 0..binding_element_count(binding){
                if let Some(data)=binding_element_data(binding,resource){
                    let mut projected;
                    let data=if let Binding::DataReference(reference)=binding {
                        projected=data.clone();
                        projected.root.proof.set_view_borrow(0,view::Borrow::projection(builder.data_value_borrow(data),reference.projection.clone()));
                        projected.ty=reference.element_layout().1.clone();
                        projected.elements=projected.elements.map(&mut |model|{
                            let mut model=*model;
                            for field in &reference.projection{model=match model{returns::Returned::OwnedValue(parent)=>builder.unpack_record(&parent,*field),returns::Returned::Value(value)=>returns::Returned::value(builder.record_component(&value,*field)),_=>unreachable!()};}
                            Box::new(model)
                        },&mut |when|when);
                        &projected
                    }else{data};
                    let fields=match binding{Binding::OwnedValue(value)=>view::resource_path(&value.value.ty, resource).unwrap(),_=>Vec::new()};
                    let input=residency::Input{parameter,fields:fields.into_iter().map(residency::Part::Field).chain([residency::Part::Elements]).collect()};
                    collect(builder,data,builder.data_value_borrow(data),builder.element_owner_bindings(data),parameter,resource,&mut 0,&mut out,&mut memory,p.access()!=Access::Write&&data.length.maximum()!=0,&input,paths,declared);
                }
            }
        }
    }
    (out,memory)
}
pub(super) fn bind_element_input(builder:&mut Builder<'_>,model:&mut returns::Returned,resource:usize,next:&mut usize,inputs:&mut ElementBindings,input:&residency::Input){
        let value=builder.returned_storage(model);let width=value.regs.len();let mut bindings=inputs.clone();
        let parameter=input.parameter;let depth=input.depth();
        let (resource,start)=*builder.view_model.element_inputs.entry(input.clone()).or_insert((resource,*next));
        for component in 0..width{
            let id=ValueIdentity::DatasetContent(parameter,resource,start+component);
            inputs.insert(id,bounds::Proof::default().with_identity(id));
            builder.view_model.parameters.insert(id,id);
            bindings.insert(ValueIdentity::ElementComponent(component),bounds::Proof::default()
                .with_identity(ValueIdentity::ElementComponent(component)).with_identity(id));
        }
        native_function::translate_in_place(model,&bindings,true);
        if let Some(value)=model.view_value_mut(){
            let indices=(0..depth).rev().map(|depth|Some(bounds::Operand::Value(ValueIdentity::ElementIndex(depth)))).collect::<Vec<_>>();
            value.proof=value.proof.clone().view_parameters(&value.ty,&indices,|component|ValueIdentity::DatasetContent(parameter,resource,start+component));
        }
        *next=start+width;
        if builder.scope.parameters().nth(parameter).unwrap().access()!=Access::Write{
            for fields in view::resource_paths(&value.ty){if let Some(data)=model_data_mut(Some(model),&fields) && matches!(data.elements,ElementFacts::Unknown){data.elements=ElementFacts::Input(bounds::Condition::default());}}
        }
}
pub(super) fn bind_parameter_elements(builder:&mut Builder<'_>,definition:outputs::Contract<'_>,paths:&BTreeSet<residency::Input>){
    for(parameter,p)in definition.parameters().enumerate(){
        if let Some(mut binding)=builder.env.remove(p.name()){
            each_binding_data(&mut binding,&mut |resource,path,data|{
                let root=residency::Input{parameter,fields:path.iter().copied().map(residency::Part::Field).chain([residency::Part::Elements]).collect()};
                let mut next=0;let mut inputs=ElementBindings::new();
                for input in paths.iter().filter(|input|input.parameter==parameter&&input.fields.starts_with(&root.fields)){
                    let mut selected=&mut *data;let mut fields=Vec::new();
                    for part in &input.fields[root.fields.len()..]{match part{
                        residency::Part::Field(field)=>fields.push(*field),
                        _=>{selected=model_data_mut(selected.elements.known_mut(),&fields).unwrap();fields.clear();},
                    }}
                    let Some(elements)=selected.elements.known_mut()else{continue;};
                    bind_element_input(builder,elements,resource,&mut next,&mut inputs,input);
                    if p.access()!=Access::Write && selected.length.maximum()!=0 {
                        residency::visit(elements,&mut input.clone(),&mut |data,input|data.residency=residency::Residency::input(input.model()));
                    }
                }
            });
            builder.env.insert(p.name().to_owned(),binding);
        }
    }
}
impl Builder<'_> {
    pub(super) async fn unknown_element_model(&self,ty:&Ty,location:(&residency::Residency,&[usize]))->Result<Box<returns::Returned>>{
        let mut proof=bounds::Proof::default();
        for(component,(scalar,_))in ty.components.iter().enumerate(){
            proof.append(&Value{ty:Ty::scalar(*scalar),regs:vec![component],proof:bounds::Proof::default().with_identity(ValueIdentity::ElementComponent(component)),uniform:false,literal:false,constant:None});
        }
        for component in view_contracts::components(ty){proof.set_view_borrow(component,view::Borrow::source(view::Source::Unresolved));}
        let mut model=unsafe { self.world.call(self.template_returned(Value{ty:ty.clone(),regs:(0..ty.components.len()).collect(),proof,uniform:false,literal:false,constant:None},true)).await }?;
        let parent=location.0.scope_indices(1,0);
        let index=ValueIdentity::ElementIndex(0);let selection=BTreeMap::from([(index,bounds::Proof::default().with_identity(index))]);
        let mut input=residency::Input{parameter:0,fields:std::iter::once(residency::Part::Selected(Some(bounds::Selector::Direct(bounds::Operand::Value(index))))).chain(location.1.iter().copied().map(residency::Part::Field)).collect()};
        residency::visit(&mut model,&mut input,&mut|data,input|data.residency=parent.project(&input.fields,&selection));
        Ok(Box::new(model))
    }
    pub(super) fn owned_resource_borrow(&self,data:&Data)->view::Borrow {
        fn collect(builder:&Builder<'_>,data:&Data,parent:view::Borrow,mut bindings:ElementBindings,out:&mut view::Borrow){
            out.union(&parent);if data.length.maximum()==0{return;}
            builder.bind_element_resource_borrows(data,&parent,&mut bindings);
            for fields in view::resource_paths(&data.ty){if let Some(child)=model_data(data.elements.known(),&fields){
                let borrow=view::resource_borrow(child).at_call(&bindings);
                let nested=element_scope_bindings(&bindings,child.ty.components.len(),true);
                collect(builder,child,borrow,nested,out);
            }}
        }
        let mut out=view::Borrow::default();collect(self,data,view::resource_borrow(data),self.element_owner_bindings(data),&mut out);out
    }
    pub(super) fn element_owner_bindings(&self,data:&Data)->ElementBindings {
        fn aliases(borrow:&view::Borrow,out:&mut ElementBindings){
            for source in &borrow.sources{match source{
                view::Source::Data(id@(ValueIdentity::Register(_)|ValueIdentity::ResourceParameter(..)))=>{out.entry(*id).or_insert_with(||bounds::Proof::default().with_identity(*id));},
                view::Source::Parameter(id@ValueIdentity::DatasetContent(..),_)=>{out.entry(*id).or_insert_with(||{let mut component_proof=bounds::Proof::default().with_identity(*id);component_proof.set_view_borrow(0,view::Borrow::source(view::Source::Parameter(*id,Vec::new())));component_proof});},
                view::Source::Element{parent,..}|view::Source::Projection{parent,..}=>aliases(parent,out),
                view::Source::Position(origin)=>aliases(&origin.resources(),out),_=>{},
            }}
        }
        fn owned(data:&Data,out:&mut ElementBindings){
            aliases(&data.root.proof.view_borrow(0),out);
            if let Some(value)=data.elements.known().and_then(returns::Returned::view_value){aliases(&value.proof.typed_view_borrow(&value.ty),out);for id in value.proof.scalar_identities(){if matches!(id,ValueIdentity::MemoryValue(..)|ValueIdentity::LoopValue(..)){out.entry(id).or_insert_with(||bounds::Proof::default().with_identity(id));}}}
            for fields in view::resource_paths(&data.ty){if let Some(child)=model_data(data.elements.known(),&fields){owned(child,out);}}
        }
        let mut out=ElementBindings::new();owned(data,&mut out);
        let ordinal=ValueIdentity::ElementIndex(0);out.insert(ordinal,bounds::Proof::default().with_identity(ordinal));
        for value in [&data.root,&data.length]{
            let proof=bounds::Proof::capture(value);
            for id in value.component_origins(0){out.insert(id,proof.clone());}
        }
        for (name,binding) in &self.env{
            let parameter=self.scope.parameters().any(|p|p.name()==*name);
            let value=match binding{Binding::Value(value)=>Some(value),Binding::OwnedValue(value)=>Some(&value.value),_=>None};
            let captured=if let Some(value)=value{
                Some((bounds::Proof::capture(value),if parameter{(0..value.regs.len()).collect()}else{view_contracts::components(&value.ty)}))
            }else if parameter && let Binding::Owned(owner)=binding{
                Some((owner.proof.clone(),(0..owner.proof.width()).collect()))
            }else{None};
            if let Some((proof,components))=captured{for component in components{
                let part=proof.project(&[component],proof.width());
                for &id in &proof.origins[component]{out.entry(id).or_insert_with(||part.clone());}
            }}
            let mut capture_source = |source: &Data| {
                for value in [&source.root, &source.length] {
                    let proof = bounds::Proof::capture(value);
                    for id in value.component_origins(0) {
                        out.entry(id).or_insert_with(|| proof.clone());
                    }
                }
            };
            view::visit_data(binding, &mut capture_source);
            if let Binding::DataReference(reference) = binding {
                capture_source(&reference.data);
            }
        }
        native_function::element_inputs(self,&mut out);
        out
    }
    pub(super) fn bind_element_resource_borrows(&self,data:&Data,parent:&view::Borrow,bindings:&mut ElementBindings) {
        let shifts=bindings.keys().filter_map(|id|match id{ValueIdentity::ElementIndex(depth)=>Some((*id,ValueIdentity::ElementIndex(depth+1))),_=>None}).collect();
        let parent=parent.output_bound(&shifts);
        let index=bounds::Operand::Value(ValueIdentity::ElementIndex(0)).at_call(bindings);
        for fields in view::resource_paths(&data.ty) {
            if let Some(resource)=model_data(data.elements.known(),&fields) {
                let id=ValueIdentity::ElementComponent(resource.root.regs[0]);
                let proof=bindings.entry(id).or_default();
                let mut borrow=proof.view_borrow(0);
                borrow.union(&view::Borrow::element(parent.clone(),fields,index));
                borrow.union(&view::resource_aliases(resource));
                proof.set_view_borrow(0,borrow);
            }
        }
    }
    fn element_index_operand(&self,index:bounds::Operand,context:(&bounds::Clause,&BTreeMap<String,Binding>))->bounds::Operand {
        match index {
            bounds::Operand::Value(id)=>{
                let proof=bounds::scoped_proof(&Ty::scalar(Scalar::U32),bounds::Proof::default().with_identity(id),context.0,context.1);
                bounds::Operand::Value(proof.origins.iter().flatten().copied().fold(id,std::cmp::min))
            },
            constant=>constant,
        }
    }
    fn element_resource_scopes(&self,resource:&view::Borrow,owner:&view::Borrow,context:(&bounds::Clause,&BTreeMap<String,Binding>))->Vec<(Vec<Vec<usize>>,bool,bounds::Condition)> {
        fn collect(builder:&Builder<'_>,borrow:&view::Borrow,owner:&view::Borrow,path:&bounds::Clause,env:&BTreeMap<String,Binding>)->Vec<(Vec<Vec<usize>>,bool,bounds::Condition)> {
            let mut paths=Vec::new();let selected=borrow.restricted(path);let root=owner.restricted(path);
            let shared=selected.sources.entries().any(|(source,when)|matches!(source,view::Source::Data(_)|view::Source::Parameter(..)|view::Source::Element{..})&&root.overlaps_source(source,&when))
                ||selected.calls.entries().any(|(call,when)|when.overlaps(&root.calls.when(call)))
                ||borrow.inputs.iter().any(|input|{
                    let when = bounds::Clause::both(&borrow.inputs.when(input), &owner.inputs.when(input));
                    when == bounds::Clause::default() || when.overlaps(path)
                });
            if shared{paths.push((Vec::new(),selected==root,bounds::Condition::constant(true)));}
            for(source,when)in borrow.sources.entries(){
                let truth=bounds::Condition::guard(when).truth_in(path);
                if truth==Some(false){continue;}
                match source {
                    view::Source::Element{parent,fields,index}=>for(mut nested,complete,choice)in collect(builder,parent,owner,path,env){
                        let choice=choice.scope_element_indices(1).logical(index.and_then(bounds::Selector::operand).map(|index|bounds::Condition::element_index(0,builder.element_index_operand(index,(path,env)))).unwrap_or_default(),false);
                        nested.push(fields.clone());paths.push((nested,complete&&truth==Some(true),choice));
                    },
                    view::Source::Projection{parent,..}=>for(nested,complete,choice)in collect(builder,parent,owner,path,env){paths.push((nested,complete&&truth==Some(true),choice));},
                    _=>{},
                }
            }
            paths
        }
        collect(self,resource,owner,context.0,context.1)
    }
    // These names belong to this target's existing element input domain. They
    // describe a stable field of that owner, not an emitted or global read.
    pub(super) async fn application_element_snapshot(&self,source:&effects::DataProjection<'_>,input:&Data,target:&effects::DataProjection<'_>,context:(&effects::LoopWrites,&bounds::Clause))->Result<bounds::Proof> {
        let(writes,path)=context;let(ty,parts)=&source.value;
        let mut proof=bounds::Proof::default().with_external_borrows(ty);
        let address_changed=writes.external||matches!(input.place.as_ref().map(Place::storage),Some(Place::Local(_,slots,..))if slots.iter().any(|slot|writes.locals.contains(slot)));
        if address_changed{return Ok(proof);}
        let loads=ApplicationLoads(self);let locations=unsafe { self.world.call(loads.resource_storage(input,&source.resource)).await }?;
        let scopes=self.element_resource_scopes(&target.resource,&source.resource,(path,&self.env));
        proof.origins.resize(ty.components.len());
        for(output,choices)in parts.iter().enumerate(){
            let mut merged=None::<bounds::Proof>;
            for &component in choices {
                let(scalar,word)=source.base.components[component];
                let written=match &locations {
                    Some(locations)=>locations.iter().any(|(location,element,layout)|{
                        if location.kind == effects::StorageWriteKind::Descendants {
                            loads.storage_writes(writes,None,None)
                        } else {
                            let range=match(layout,source.index){
                                (DataLayout::Declared,Some(bounds::Operand::Constant(Scalar::U32,index)))=>{
                                    Some(application_byte_range(index, u64::from(ir::align_up(element.size, element.align)), word, scalar.size()))
                                },
                                _=>None,
                            };
                            loads.storage_writes(writes,Some(location.root),range)
                        }
                    }),
                    None=>loads.storage_writes(writes,None,None),
                };
                for(scope,complete,parents)in &scopes {
                    let selected=match source.index {
                        Some(index)if scope.is_empty()=>target.index.is_some_and(|target|bounds::Condition::index_equal(index,target).truth_in(path)==Some(true)),
                        Some(index)=>bounds::Condition::element_index(scope.len()-1,index).truth_in(&parents.assume(path,true))==Some(true),
                        None=>false,
                    };
                    let candidate=if !written&&*complete&&selected {
                        let identity=if scope.is_empty(){ValueIdentity::ElementComponent(component)}else{ValueIdentity::ElementParent(scope.len()-1,component)};
                        bounds::Proof::default().with_identity(identity)
                    }else{bounds::Proof::default()};
                    if let Some(merged)=&mut merged{merged.join(&candidate,1,None);}else{merged=Some(candidate);}
                }
            }
            if let Some(merged)=merged{proof.origins[output]=merged.origins.first().cloned().unwrap_or_default();}
        }
        Ok(proof)
    }
    pub(super) fn application_element_scopes(&self,sources:&[ValueIdentity],resource:&view::Borrow,data:&Data,context:(&bounds::Clause,&BTreeMap<String,Binding>))->Vec<(Vec<Vec<usize>>,bool,bounds::Condition)> {
        if sources==[data.root.identity()]{return vec![(Vec::new(),true,bounds::Condition::constant(true))];}
        let mut paths=BTreeMap::new();
        if sources.contains(&data.root.identity()){paths.insert(Vec::new(),(true,bounds::Condition::constant(true)));}
        let owner=view::resource_borrow(data);
        let owners=std::iter::once(&owner).chain(self.loop_contexts.iter().filter_map(|context|context.view_resources.get(&data.root.identity())));
        for owner in owners{for(path,complete,choice)in self.element_resource_scopes(resource,owner,context){paths.entry(path).and_modify(|(old,selection)|{*old|=complete;*selection=selection.clone().logical(choice.clone(),true);}).or_insert((complete,choice));}}
        paths.into_iter().map(|(path,(complete,choice))|(path,complete,choice)).collect()
    }
    pub(super) async fn assign_application_element(&mut self,data:DataReference,index:&Expr,projection:&[Expr],op:&str,rhs:&Expr,span:Span)->Result<()> {
        let Some(mut place)=unsafe { self.world.call(self.application_index(data.clone(),index)).await }?else{return Ok(())};
        for part in projection {
            match part.kind() {
                ExprKind::Member(_,field)=>{
                    let (ty,components)=member_type(place.ty(),field,self.scope.source(),part.span())?;
                    place=place.project(ty,&components);
                }
                ExprKind::Index(_,index)=>{
                    let held=self.hold_binding(Binding::DataReference(data.clone()));
                    let value=unsafe { self.world.call(self.expr(&index)).await };
                    self.env.remove(&held);
                    let Some(value)=value? else{return Ok(());};
                    place=self.array_index(place,value,index.span())?;
                }
                _=>unreachable!(),
            }
        }
        unsafe { self.world.call(self.assign_owned_storage(place,op,rhs,span)).await }
    }
    // These are the original already-evaluated metadata positions, not a second element table.
    fn element_selection(
        &self, place:Option<&Place>, first:usize, count:usize,
        mut bind:impl FnMut(ValueIdentity,usize,Option<bounds::IntegerExpression>),
    )->Option<owned_presence::Presence> {
        let mut current=place;let mut selected=owned_presence::Presence::All;
        for depth in first..first+count{
            let Place::ApplicationElement{index,index_value,index_expression,parent,..}=current.map(Place::storage)?else{return None;};
            let actual=match *index_value{
                bounds::Operand::Constant(_,at)=>ownership::ApplicationIndex::Constant(at as u32),
                bounds::Operand::Value(id)=>{
                    bind(id,depth,*index_expression);
                    ownership::ApplicationIndex::Value(id,*index)
                },
            };
            selected=selected.and(owned_presence::Presence::indices(Comparison::Equal,ownership::ApplicationIndex::Value(ValueIdentity::ElementIndex(depth),depth),actual));current=parent.as_deref();
        }
        Some(selected)
    }
    async fn assign_application_element_model(&mut self,data:&DataReference,place:&Place,paths:&[Vec<usize>],value:Option<&returns::Returned>)->Result<()> {
        let resource=view::resource_borrow(&data.data);let one=self.constant(Scalar::U32,1);
        let names=self.env.keys().cloned().collect::<Vec<_>>();
        for name in names {
            let mut binding=self.env.remove(&name).unwrap();
            for resource_index in 0..binding_element_count(&binding){
                let Some(target)=binding_element_data_mut(&mut binding,resource_index)else{continue;};
                let scopes=self.application_element_scopes(&data.sources,&resource,target,(&self.path,&self.env));let unique=scopes.len()==1;
                for(scope,complete_scope,_)in scopes {
                    let count=scope.len()+1;
                    let precise=unique&&complete_scope&&paths.len()==1;
                    let qualifier=if precise{bounds::Condition::constant(true)}else{bounds::Condition::default()};
                    let mut indices = BTreeMap::new();
                    let mut computations = Vec::new();
                    let selection = self.element_selection(Some(place),0,count,|id,depth,expression|{
                        if precise {
                            indices.entry(id).or_insert(ValueIdentity::ElementIndex(depth));
                            computations.extend(expression.map(|value| (id, value)));
                        }
                    });
                    let selected = qualifier.logical(match &selection{Some(selection)=>selection.condition(),None=>bounds::Condition::default()},false)
                        .with_index_computations(computations);
                    let presence=selection.filter(|_|precise);
                    let mut complete_scope=bounds::Condition::constant(complete_scope);
                    let mut target=Some(&mut *target);
                    for fields in scope{target=match target{
                        Some(target)=>{unsafe { self.world.call(self.expand_current_element_facts(target)).await }?;complete_scope=complete_scope.clone().logical(bounds::Condition::comparison(Comparison::Equal,&target.length,&one),false);model_data_mut(target.elements.known_mut(),&fields)},
                        None=>None,
                    };}
                    let Some(target)=target else{continue;};unsafe { self.world.call(self.expand_current_element_facts(target)).await }?;
                    if value.is_none() && matches!(target.elements, ElementFacts::Unknown) {
                        target.elements = ElementFacts::Known(unsafe { self.world.call(self.unknown_element_model(&target.ty, (&target.residency, &[]))).await }?);
                    }
                    for projection in paths {
                        let mut fresh = match value {
                            Some(value) => self.capture_element_model(target, projection, value.clone(),presence.as_ref().map(|_|&indices)),
                            None => {
                                let mut current = target.elements.known().unwrap();
                                for &field in projection {
                                    let returns::Returned::OwnedValue(parent) = current else { unreachable!() };
                                    current = parent.payloads[field].as_deref().unwrap();
                                }
                                let mut inactive = Box::new(current.clone());
                                inactive.restrict_owned(&owned_presence::Presence::None);
                                inactive
                            }
                        };
                        let complete=bounds::Condition::constant(unique&&paths.len()==1&&matches!(place.storage(),Place::ApplicationElement{index_range:(0,0),..})).logical(complete_scope.clone(),false).logical(bounds::Condition::comparison(Comparison::Equal,&target.length,&one),false);
                        let truth=complete.truth_in(&self.path);
                        if projection.is_empty(){
                            target.elements=match(std::mem::take(&mut target.elements),truth){
                                (_,Some(true))=>ElementFacts::Known(fresh),
                                (ElementFacts::Known(previous),truth)=>{
                                    let incoming=fresh.clone();let old=previous.clone();
                                    if truth==Some(false){fresh.join(*previous,true,None);}else{let mut common=fresh.clone();common.join(*previous,true,None);fresh.join(*common,true,Some(&complete));}
                                    if let Some(presence) = &presence {
                                        let opposite = presence.clone().not();
                                        fresh.select_presence([(presence, incoming.as_ref()), (&opposite, old.as_ref())]);
                                    }
                                    residency::select_elements(&mut fresh,&incoming,&old,&selected,count);ElementFacts::Known(fresh)
                                },
                                (previous,Some(false))=>previous.common(ElementFacts::Known(fresh)),
                                (previous,None)=>{let incoming=ElementFacts::Known(fresh);incoming.clone().selected(previous.common(incoming),&complete)},
                            };
                            continue;
                        }
                        let mut stored=target.elements.known_mut();
                        let (last,prefix)=projection.split_last().unwrap();
                        for field in prefix{stored=stored.and_then(|stored|match stored{returns::Returned::OwnedValue(parent)=>parent.payloads[*field].as_deref_mut(),_=>None});}
                        let Some(returns::Returned::OwnedValue(parent))=stored else{continue;};
                        let stored=&mut parent.payloads[*last];
                        *stored=match(stored.take(),truth){
                            (_,Some(true))=>Some(fresh),
                            (Some(previous),truth)=>{
                                let incoming=fresh.clone();let old=previous.clone();
                                if truth==Some(false){fresh.join(*previous,true,None);}else{let mut common=fresh.clone();common.join(*previous,true,None);fresh.join(*common,true,Some(&complete));}
                                if let Some(presence) = &presence {
                                    let opposite = presence.clone().not();
                                    fresh.select_presence([(presence, incoming.as_ref()), (&opposite, old.as_ref())]);
                                }
                                    residency::select_elements(&mut fresh,&incoming,&old,&selected,count);Some(fresh)
                            },
                            (None,_)=>None,
                        };
                    }
                }
            }
            self.env.insert(name,binding);
        }
        Ok(())
    }
    fn owned_element_projections(ty:&Ty,wanted:&Ty,words:&[u32],indexed:bool,offset:u32,path:&mut Vec<usize>,into:&mut Vec<Vec<usize>>){
        let actual=ty.components.iter().map(|(_,word)|offset+word).collect::<Vec<_>>();
        if ty==wanted && (if indexed{actual.iter().all(|word|words.contains(word))}else{actual==words}){into.push(path.clone());return;}
        if !ty.owns_resources() || ty.has_variants(){return;}
        for field in 0..ty.aggregate_len(){let(at,child)=ty.aggregate_part(field);if child.owns_resources(){path.push(field);Self::owned_element_projections(child,wanted,words,indexed,offset+at,path,into);path.pop();}}
    }

    pub(super) fn task_dataset_output_reference(&self, target: &view::Borrow, ty: &Ty) -> Option<DataReference> {
        let target = target.restricted(&self.path);
        for source in &target.sources {
            let view::Source::Position(origin) = source else { continue; };
            let address::Root::Resource { borrow, index: None } = &origin.root else { continue; };
            for binding in self.env.values() {
                for index in 0..binding_element_count(binding) {
                    let Some(data) = binding_element_data(binding, index) else { continue; };
                    for (fields, _, _) in self.application_element_scopes(&[], borrow, data, (&self.path, &self.env)) {
                        let data = fields.iter().try_fold(data, |data, path| model_data(data.elements.known(), path));
                        let Some(data) = data else { continue; };
                        if address::Layout::of(&data.ty) != origin.base { continue; }
                        let mut projections = Vec::new();
                        Self::owned_element_projections(&data.ty, ty, &origin.words, false, 0, &mut Vec::new(), &mut projections);
                        if let Some(projection) = projections.into_iter().next() {
                            let mut reference = DataReference::direct(data.clone());
                            reference.sources.clear();
                            reference.projection = projection;
                            reference.data.root.proof.set_view_borrow(0, borrow.clone());
                            return Some(reference);
                        }
                    }
                }
            }
        }
        None
    }

    fn application_owned_references(&self, place: &Place, prefer_owner: bool) -> Vec<(DataReference, Vec<Vec<usize>>)> {
        let Place::ApplicationElement { sources, resource, words, .. } = place.storage() else { unreachable!() };
        let reference = |data: &Data| {
            let mut paths = Vec::new();
            Self::owned_element_projections(
                &data.ty, place.ty(), words, matches!(place, Place::Indexed { .. }), 0, &mut Vec::new(), &mut paths,
            );
            if paths.is_empty() {
                return None;
            }
            let mut data = data.clone();
            data.root.proof.set_view_borrow(0, resource.clone());
            Some((DataReference::direct(data), paths))
        };

        // A detached resource still aliases its former storage path. The live direct model owns the
        // bound indices and residency used by a read of that resource.
        if prefer_owner && let [source] = sources.as_slice()
            && let Some(owner) = self.env.values().flat_map(Binding::application_resources)
                .filter(|data| data.ownership != Ownership::Moved && data.root.identity() == *source)
                .find_map(&reference)
        {
            return vec![owner];
        }

        let mut references = Vec::new();
        for binding in self.env.values() {
            let mut collect = |data: &Data| {
                for (scope, _, _) in self.application_element_scopes(sources, resource, data, (&self.path, &self.env)) {
                    let mut data = data;
                    for fields in scope {
                        data = model_data(data.elements.known(), &fields).unwrap();
                    }
                    references.extend(reference(data));
                }
            };
            match binding {
                Binding::DataReference(reference) => collect(&reference.data),
                _ => view::visit_data(binding, collect),
            }
        }
        references
    }

    pub(super) fn borrowed_element_storage(&self, place: &Place) -> bool {
        let Place::ApplicationElement { sources, resource, .. } = place.storage() else {
            return false;
        };
        self.env.values().any(|binding| match binding {
            Binding::ApplicationData(data)
                if data.ownership == Ownership::Borrowed && data.access.writes()
                    && matches!(data.layout, DataLayout::Parameter { .. }) =>
            {
                !self.application_element_scopes(sources, resource, data, (&self.path, &self.env)).is_empty()
            }
            _ => false,
        })
    }

    pub(super) async fn application_owned_argument(&mut self, place: &Place, read: bool, span: Span) -> Result<returns::Returned> {
        let loaded = if read { Some(unsafe { self.world.call(self.read_storage_value(place, span, None)).await }?) } else { None };
        let references=self.application_owned_references(place, true);let mut values=Vec::new();
        for(mut data,paths)in references{for path in paths{data.projection=path;values.push(unsafe { self.world.call(self.materialize_element(&data,loaded.clone(),place)).await }?);}}
        let mut models=values.into_iter();
        let mut model=models.next().unwrap();for other in models{model.join(other,false,None);}
        owned_borrows::set_storage(&mut model, place.clone());
        Ok(model)
    }
    pub(super) async fn assign_application_owned_argument(&mut self,place:&Place,value:Option<&returns::Returned>)->Result<()> {
        for(data,paths)in self.application_owned_references(place, false){unsafe { self.world.call(self.assign_application_element_model(&data,place,&paths,value)).await }?;}
        Ok(())
    }
    fn capture_element_model(
        &self,data:&Data,projection:&[usize],mut model:returns::Returned,
        indices:Option<&BTreeMap<ValueIdentity,ValueIdentity>>,
    )->Box<returns::Returned>{
        model.bind_outputs(None,&bounds::OutputBindings::new(),&bounds::Clause::default());
        let value=self.returned_storage(&model);let mut bindings=self.element_owner_bindings(data);
        // The stored model uses the destination ordinal on the selected write arm.
        for (&source,&ordinal) in indices.into_iter().flatten(){
            let proof=bindings.entry(source).or_default();
            *proof=std::mem::take(proof).with_identity(ordinal);
        }
        let components=owned_records::path_components(&data.ty,projection);
        for (component,stored) in components.iter().enumerate(){
            let id=ValueIdentity::ElementComponent(*stored);let proof=bounds::Proof::default().with_identity(id);
            bindings.insert(id,proof.clone());
            for source in value.component_origins(component){bindings.entry(source).or_insert_with(||proof.clone());}
        }
        for fields in view::resource_paths(&value.ty){if let Some(resource)=model_data(Some(&model),&fields){
            let(mut offset,mut ty)=(0,&value.ty);
            for field in fields{let(at,next)=if ty.has_variants(){(ty.variant_payload_offset(),ty.variants[field].ty.as_ref())}else{ty.aggregate_part(field)};offset+=at;ty=next;}
            let component=value.ty.components.iter().position(|(_,word)|*word==offset).unwrap();
            for source in resource.root.component_origins(0){
                let proof=bindings.entry(source).or_default();
                *proof=std::mem::take(proof).with_identity(ValueIdentity::ElementComponent(components[component]));
            }
        }}
        let original=model.clone();native_function::rebind_model(&mut model,components);
        native_function::translate_returned(&mut model,&original,&bindings,true);
        if let Some(value)=model.view_value_mut(){
            value.proof.origins.resize(value.regs.len());
            for(component,origins)in value.proof.origins.iter_mut().enumerate(){
                let id=ValueIdentity::ElementComponent(value.regs[component]);
                if !origins.contains(&id){origins.push(id);}
            }
        }
        self.close_stored_resources(&mut model,&original,&bindings);Box::new(model)
    }
    pub(super) async fn materialize_element(&mut self,data:&DataReference,value:Option<Value>,place:&Place)->Result<returns::Returned>{
        let mut model=*unsafe { self.world.call(self.element_model(&data.ty,&data.elements,(&data.residency,&[]),self.scope.span())).await }?;
        for field in &data.projection{
            let returns::Returned::OwnedValue(owner)=model else{unreachable!()};
            model=self.unpack_record(&owner,*field);
        }
        let original=model.clone();let storage=self.returned_storage(&model);let mut bindings=self.element_owner_bindings(data);
        let mut selected=Some(place);let mut depth=0;let mut parent_indices=BTreeMap::new();
        while let Some(Place::ApplicationElement{index_value,index_expression,index_range,parent,..})=selected.map(Place::storage){
            let proof = self.path_proof(
                &Ty::scalar(Scalar::U32), bounds::Proof::element_operand(*index_value, *index_range)
                    .with_domains(index_expression.iter().copied().map(IndexDomain::Computed).collect()),
            );
            if depth!=0{parent_indices.insert(ValueIdentity::ElementIndex(depth-1),proof.clone());}
            for &identity in proof.origins.first().into_iter().flatten() {
                bindings.entry(identity).or_insert_with(|| proof.clone());
            }
            bindings.insert(ValueIdentity::ElementIndex(depth), proof);
            selected=parent.as_deref();depth+=1;
        }
        let registers = if let Some(value) = value {
            let components=data.components();
            for(component,index)in components.into_iter().zip(0..value.regs.len()){
                let loaded=self.value_component(&value,index);
                let proof=self.path_proof(&loaded.ty,bounds::Proof::capture(&loaded));
                bindings.insert(ValueIdentity::ElementComponent(component),proof.clone());
                for source in storage.component_origins(index).into_iter().filter(|source|matches!(source,ValueIdentity::DatasetContent(..))){
                    bindings.insert(source,{let mut component_proof=proof.clone();component_proof.set_view_borrow(0,storage.proof.view_borrow(index));component_proof});
                }
            }
            value.regs
        } else {
            storage.regs
        };
        self.bind_element_resource_borrows(data,&self.data_value_borrow(data),&mut bindings);
        native_function::rebind_model(&mut model,registers);
        native_function::translate_returned(&mut model,&original,&bindings,true);
        let borrow=self.data_value_borrow(&data.data);
        owned_borrows::each_data(&mut model,&mut Vec::new(),&mut|child,path|{
            let mut fields=data.projection.clone();fields.extend_from_slice(path);
            let index=match place.storage(){Place::ApplicationElement{index_value,..}=>Some(*index_value),_=>None};
            if data.elements.known().is_none(){
                let selected = match place.storage() {
                    Place::ApplicationElement { index_expression, .. } => index_expression.and_then(bounds::IntegerExpression::selector),
                    _ => None,
                }.or_else(|| index.map(bounds::Selector::Direct));
                let part = residency::Part::Selected(selected);
                let path=std::iter::once(part).chain(fields.iter().copied().map(residency::Part::Field)).collect::<Vec<_>>();
                // Data's stored parent indices exclude the element being loaded now.
                child.residency=data.residency.element_indices(&parent_indices).project(&path,&bindings);
            }
            child.root.proof.set_view_borrow(0,child.root.proof.view_borrow(0).joined(view::Borrow::element(borrow.clone(),fields,index)));
        });
        // Data.elements uses the same logical ordinal slots as its value model.
        // Bind those selections at the actual load before native cleanup consumes them.
        fn bind_presence(when:&owned_presence::Presence,indices:&[ownership::ApplicationIndex],depth:usize)->owned_presence::Presence{
            use owned_presence::Presence;
            let bind=|index:&ownership::ApplicationIndex|match index{
                ownership::ApplicationIndex::Value(ValueIdentity::ElementIndex(at),_)if *at>=depth=>indices[*at-depth],
                index=>*index,
            };
            match when{
                Presence::Selected(operator,a,b)=>Presence::indices(*operator,bind(a),bind(b)),
                Presence::Not(a)=>bind_presence(a,indices,depth).not(),
                Presence::Both(a,b)=>bind_presence(a,indices,depth).and(bind_presence(b,indices,depth)),
                Presence::Either(a,b)=>bind_presence(a,indices,depth).or(bind_presence(b,indices,depth)),
                when=>when.clone(),
            }
        }
        fn bind_model(model:&mut returns::Returned,indices:&[ownership::ApplicationIndex],depth:usize){
            let bind=|mode:&mut Ownership|if let Ownership::Conditional(when)=mode{*when=owned_presence::PresenceNode::new(bind_presence(when,indices,depth));};
            match model{
                returns::Returned::OwnedValue(value)=>{bind(&mut value.ownership);for child in value.payloads.iter_mut().flatten(){bind_model(child,indices,depth);}},
                returns::Returned::Dataset(data)=>{bind(&mut data.ownership);data.elements=std::mem::take(&mut data.elements).map(&mut|mut model|{bind_model(&mut model,indices,depth+1);model},&mut|when|when);},
                _=>{},
            }
        }
        let mut indices=Vec::new();let mut current=Some(place);
        while let Some(Place::ApplicationElement{index,index_value,parent,..})=current.map(Place::storage){
            indices.push(match index_value{bounds::Operand::Constant(_,at)=>ownership::ApplicationIndex::Constant(*at as u32),bounds::Operand::Value(id)=>ownership::ApplicationIndex::Value(*id,*index)});current=parent.as_deref();
        }
        bind_model(&mut model,&indices,0);self.resolve_owned_model(&mut model,None);
        Ok(model)
    }
    pub(super) async fn application_cursor_input(&mut self,data:&DataReference,index:&Value)->Result<bounds::Proof> {
        let model=unsafe { self.world.call(self.element_model(&data.data.ty,&data.data.elements,(&data.data.residency,&[]),self.scope.span())).await }?;
        let value=self.returned_storage(&model);let mut bindings=self.element_owner_bindings(&data.data);
        for(component,(scalar,_))in value.ty.components.iter().enumerate(){
            let input=bounds::Proof::default().with_identity(ValueIdentity::Register(self.reg(*scalar)));
            bindings.insert(ValueIdentity::ElementComponent(component),input.clone());
            for source in value.component_origins(component).into_iter().filter(|source|matches!(source,ValueIdentity::DatasetContent(..))){bindings.insert(source,input.clone());}
        }
        bindings.insert(ValueIdentity::ElementIndex(0),bounds::Proof::capture(index));
        let components=data.components();
        let mut proof=value.proof.project_numeric_at_call(&components,value.regs.len(),&bindings);
        for(output,component)in components.iter().enumerate(){
            for source in value.component_origins(*component).into_iter().filter(|source|matches!(source,ValueIdentity::DatasetContent(..))){
                let scalar=value.ty.components[*component].0;proof.mark_domain(output,IndexDomain::CommonRange(source,scalar,scalar,scalar,scalar));
            }
        }
        Ok(proof)
    }
    pub(super) async fn application_element_proof(&mut self,place:&Place,regs:&[Reg],reads:&[(usize,usize)])->Result<Option<bounds::Proof>>{
        let Place::ApplicationElement{sources,resource:borrow,words,..}=place else{return Ok(None)};let mut result=None;
        let mut projections:Vec<Vec<view_contracts::ElementRead>>=Vec::new();let mut pending=false;
        let names=self.env.keys().cloned().collect::<Vec<_>>();
        for name in names{
            let mut binding=self.env[&name].clone();
            for resource in 0..binding_element_count(&binding){
                if let Some(data)=binding_element_data_mut(&mut binding,resource)
                    && self.resolve_ownership(&data.ownership,None).available(){
                    for(scope,_,_)in self.application_element_scopes(sources,borrow,data,(&self.path,&self.env)){
                        let mut data=&mut *data;let mut parent=self.data_value_borrow(data);
                        for fields in scope{
                            unsafe { self.world.call(self.expand_current_element_facts(data)).await }?;parent=view::Borrow::element(parent,fields.clone(),None);
                            let Some(child)=model_data_mut(data.elements.known_mut(),&fields)else{return Ok(None)};data=child;
                        }
                        unsafe { self.world.call(self.expand_current_element_facts(data)).await }?;
                        let Some(components)=words.iter().map(|word|data.ty.components.iter().position(|(_,at)|at==word)).collect::<Option<Vec<_>>>()else{return Ok(None)};
                        let Some(model)=data.elements.known()else{return Ok(None)};
                        let value=self.returned_storage(model);let mut bindings=self.element_owner_bindings(data);
                        for(component,reg)in components.iter().zip(regs){
                            let proof=bounds::Proof::default().with_identity(ValueIdentity::Register(*reg));
                            bindings.insert(ValueIdentity::ElementComponent(*component),proof.clone());
                            for source in value.component_origins(*component).into_iter().filter(|source|matches!(source,ValueIdentity::DatasetContent(..)|ValueIdentity::MemoryValue(..)|ValueIdentity::LoopValue(..))){
                                bindings.insert(source,{let mut component_proof=proof.clone();component_proof.set_view_borrow(0,value.proof.view_borrow(*component));component_proof});
                            }
                        }
                        let mut selected=Some(place);let mut depth=0;
                        while let Some(Place::ApplicationElement{index_value,index_expression,index_range,parent,..})=selected.map(Place::storage){
                            bindings.insert(ValueIdentity::ElementIndex(depth),bounds::Proof::element_operand(*index_value,*index_range).with_domains(index_expression.iter().copied().map(IndexDomain::Computed).collect()));
                            selected=parent.as_deref();depth+=1;
                        }
                        self.bind_element_resource_borrows(data,&parent,&mut bindings);
                        let mut proof=value.proof.project(&components,value.regs.len()).at_call(&bindings);
                        if !reads.is_empty() {
                            pending=pending||value.proof.any_scalar_identity(&|source|matches!(source,ValueIdentity::MemoryValue(..)|ValueIdentity::LoopValue(..)));
                            let bindings=Arc::new(bindings);
                            if projections.is_empty(){projections.resize_with(regs.len(),Vec::new);}
                            for(target,component)in components.iter().enumerate(){
                                projections[target].push(view_contracts::ElementRead{scalar:value.ty.components[*component].0,proof:value.proof.project(&[*component],value.regs.len()),bindings:bindings.clone()});
                            }
                        }
                        for(target,component)in components.iter().enumerate(){
                            for source in value.component_origins(*component).into_iter().filter(|source|matches!(source,ValueIdentity::DatasetContent(..))){
                                let scalar=value.ty.components[*component].0;proof.mark_domain(target,IndexDomain::CommonRange(source,scalar,scalar,scalar,scalar));
                            }
                        }
                        if let Some(previous)=&mut result{bounds::Proof::join(previous,&proof,regs.len(),None);}else{result=Some(proof);}
                    }
                }
            }
            self.env.insert(name,binding);
        }
        if pending && let Some(proof)=&mut result {
            let mut projections=projections.into_iter().map(|values|(!values.is_empty()).then(||Arc::<[view_contracts::ElementRead]>::from(values))).collect::<Vec<_>>();
            for &(component,usage) in reads {
                if let (Some(values),view::Requirement::Dataset{values:target,..})=(projections.get_mut(component).and_then(Option::take),&mut self.view_model.uses[usage].requirement) {
                    *target=Some(values);*proof=std::mem::take(proof).with_component_identity(component,ValueIdentity::MemoryValue(usage,0));
                }
            }
        }
        Ok(result)
    }
    pub(super) async fn update_application_elements(&mut self,sources:&[ValueIdentity],resource:&view::Borrow,words:&[u32],update:ElementUpdate<'_>)->Result<()> {
        let names=self.env.keys().cloned().collect::<Vec<_>>();
        let index=match &update{ElementUpdate::Element{index,..}|ElementUpdate::Bytes{index,..}=>*index,_=>None};
        let when=match &update{ElementUpdate::Element{when,..}=>*when,_=>None};
        let range=index.map(|(_,range)|range);
        let one=(range==Some((0,0))).then(||self.constant(Scalar::U32,1));
        let operand = index.map(|(index, _)| index);
        let operand = operand.as_ref().map_or(ptr::null(), ptr::from_ref);
        let predicate = when.map_or(ptr::null(), ptr::from_ref);
        for name in names{
            let mut binding=self.env[&name].clone();
            for resource_index in 0..binding_element_count(&binding){
                let Some(data)=binding_element_data_mut(&mut binding,resource_index)else{continue;};
                let scopes=self.application_element_scopes(sources,resource,data,(&self.path,&self.env));let unique=scopes.len()==1;
                for(scope,complete_scope,parents)in scopes {
                    let mut selected: Option<bounds::Condition> = None;
                    let coverage = prepare_element_write(unique, complete_scope,
                        matches!(update, ElementUpdate::WholeFacts(_)), one.is_some(),
                        operand, predicate, |term, payload| {
                            let term = match term {
                                ElementWriteTerm::Parents => parents.scope_element_indices(1),
                                ElementWriteTerm::Index => bounds::Condition::element_index(0,
                                    self.element_index_operand(unsafe { *payload.cast::<bounds::Operand>() },
                                        (&self.path, &self.env))),
                                ElementWriteTerm::Unknown => bounds::Condition::default(),
                                ElementWriteTerm::When => unsafe { &*payload.cast::<bounds::Condition>() }.clone(),
                            };
                            selected = Some(match selected.take() {
                                Some(condition) => condition.logical(term, false),
                                None => term,
                            });
                        });
                    let mut complete = bounds::Condition::constant(coverage != ElementWriteCoverage::Partial);
                    let singleton = one.as_ref().filter(|_| coverage == ElementWriteCoverage::Singleton);
                    let mut selected_data = Some(&mut *data);
                    for fields in scope {
                        let Some(parent) = selected_data else { break; };
                        unsafe { self.world.call(self.expand_current_element_facts(parent)).await }?;
                        if let Some(one) = singleton {
                            complete = complete.logical(bounds::Condition::comparison(Comparison::Equal, &parent.length, one), false);
                        }
                        selected_data = model_data_mut(parent.elements.known_mut(), &fields);
                    }
                    let Some(data) = selected_data else { continue; };
                    unsafe { self.world.call(self.expand_current_element_facts(data)).await }?;
                let current = data.elements.known().map(|elements| std::cell::LazyCell::new(|| {
                    let old = match elements.view_value() {
                        Some(value) => std::borrow::Cow::Borrowed(value),
                        None => std::borrow::Cow::Owned(self.returned_storage(elements)),
                    };
                    let previous = bounds::Proof::capture(&old);
                    (old, previous)
                }));
                let mut byte_values = Vec::new();
                let components = match &update {
                    ElementUpdate::Bytes { effect, written_bindings, .. } => {
                        let borrow = Arc::new(resource.clone());
                        let layout = address::Layout::of(&data.ty);
                        address::select_write_components(&data.ty.components, None, |component| {
                            let (scalar, word) = data.ty.components[component];
                            let position = Position::Borrowed(borrow.clone(), layout.clone(), word);
                            let Some(current) = &current else {
                                return effect.written_bytes(&position, scalar, None) != 0;
                            };
                            let proof = effect.written_numeric_value(&position, scalar, None, written_bindings, || {
                                current.1.project(&[component], current.0.regs.len()).numeric_at_call(&BTreeMap::new())
                            });
                            if let Some(proof) = proof {
                                byte_values.push(proof);
                                true
                            } else {
                                false
                            }
                        })
                    }
                    _ => address::select_write_components(&data.ty.components, Some(words), |_| false),
                };
                if components.is_empty() { continue; }
                data.prefixes.invalidate(&data.ty.components, &components);
                let mut updated = {
                    let Some(current) = current else { continue; };
                    let (old, previous) = &*current;
                    let mut bindings = self.element_owner_bindings(data);
                    let written = if let ElementUpdate::Element { proof: fresh, .. } = &update {
                        let mut incoming = bindings.clone();
                        bind_element_origins(&mut incoming, fresh, None, &components);
                        fresh.at_call(&incoming)
                    } else if matches!(update, ElementUpdate::Bytes { .. }) {
                        let mut proof = bounds::Proof::default();
                        for (target, value) in byte_values.into_iter().enumerate() {
                            proof.assign(&[target], components.len(), value);
                        }
                        proof
                    } else {
                        bounds::Proof::default()
                    };
                    install_element_scope_inputs(&mut bindings, old.regs.len());
                    bind_element_origins(&mut bindings, &old.proof, Some(&old.regs), &components);
                    for id in previous.scalar_identities().into_iter().filter(|id| matches!(id, ValueIdentity::ElementIndex(_))) {
                        bindings.insert(id, bounds::Proof::default().with_identity(id));
                    }
                    let mut updated = Value {
                        ty: old.ty.clone(),
                        regs: old.regs.clone(),
                        proof: previous.at_call(&bindings),
                        uniform: old.uniform,
                        literal: old.literal,
                        constant: None,
                    };
                    updated.proof.assign(&components,old.regs.len(),written);
                    if let ElementUpdate::WholeFacts(proof)=&update {
                        updated.proof.assign_elements(&components,old.regs.len(),proof);
                    }
                    let mut query = ElementCoverageQuery {
                        condition: complete, length: &data.length, path: &self.path,
                    };
                    let keep_old = unsafe {
                        finish_element_write(coverage, one.as_ref().map_or(ptr::null(), ptr::from_ref).cast(),
                            predicate.cast(), ptr::from_mut(&mut query).cast(),
                            include_element_coverage, element_coverage_complete)
                    } != 0;
                    if keep_old {
                        let mut proof=updated.proof.project(&components,old.regs.len());
                        proof.join_condition(&previous.project(&components,old.regs.len()),components.len(),selected.as_ref());
                        updated.proof.assign(&components,old.regs.len(),proof);
                    }
                    updated
                };
                updated.proof.origins.resize(updated.regs.len());
                for(component,origins)in updated.proof.origins.iter_mut().enumerate(){
                    let identity=ValueIdentity::ElementComponent(updated.regs[component]);
                    if !origins.contains(&identity){origins.push(identity);}
                }
                updated.proof.retain_view_borrows(&updated.ty);
                for path in view::resource_paths(&updated.ty){
                    if let Some(inner)=model_data_mut(data.elements.known_mut(),&path){
                        let handle=inner.root.regs[0];let length=inner.length.regs[0];
                        let borrow=inner.root.proof.view_borrow(0);
                        inner.root=self.value_component(&updated,handle);inner.length=self.value_component(&updated,length);
                        inner.root.proof={let mut component_proof=std::mem::take(&mut inner.root.proof).with_identity(ValueIdentity::ElementComponent(handle));component_proof.set_view_borrow(0,borrow);component_proof};
                        if components.contains(&handle)||components.contains(&length){
                            let original=unsafe { self.world.call(self.element_model(&inner.ty,&inner.elements,(&inner.residency,&[]),self.scope.span())).await }?;
                            let mut elements=unsafe { self.world.call(self.unknown_element_model(&inner.ty,(&inner.residency,&[]))).await }?;
                            residency::visit(&mut elements,&mut residency::Input::new(0),&mut|data,input|{
                                if let Some(source)=residency::model_location(&original,&input.fields){data.residency=source.residency.clone();}
                            });
                            inner.elements=ElementFacts::Known(elements);
                        }
                    }
                }
                if let Some(value) = data.elements.known_mut().and_then(returns::Returned::view_value_mut) {
                    *value = updated;
                }
                }
            }
            self.env.insert(name,binding);
        }
        Ok(())
    }
    fn projected_element_model<'a>(&mut self, model: &'a returns::Returned, projection: &[usize]) -> std::borrow::Cow<'a, returns::Returned> {
        use std::borrow::Cow;
        projection.iter().fold(Cow::Borrowed(model), |model, field| {
            Cow::Owned(match model.as_ref() {
                returns::Returned::OwnedValue(parent) => self.unpack_record(parent, *field),
                value => returns::Returned::value(self.record_component(&self.returned_storage(value), *field)),
            })
        })
    }
    fn replace_element_model(&self, stored: &mut returns::Returned, projection: &[usize], fresh: returns::Returned) {
        let Some((field, rest)) = projection.split_first() else { *stored = fresh; return; };
        let incoming = self.returned_storage(&fresh);
        let value = stored.view_value_mut().unwrap();
        let components = incoming.regs.iter().map(|reg| value.regs.iter().position(|parent| parent == reg).unwrap()).collect::<Vec<_>>();
        value.proof = bounds::Proof::capture(value);
        value.proof.assign(&components, value.regs.len(), bounds::Proof::capture(&incoming));
        value.constant = value.proof.known_value(&value.ty);
        value.uniform &= incoming.uniform;
        if let returns::Returned::OwnedValue(parent) = stored
            && parent.value.ty.aggregate_part(*field).1.owns_resources() {
            self.replace_element_model(parent.payloads[*field].as_deref_mut().unwrap(), rest, fresh);
        }
    }
    pub(super) async fn apply_application_prefixes<'a>(
        &mut self, reference: &DataReference, facts: impl Iterator<Item = (u32, &'a view::Borrow)> + Clone,
    ) -> Result<()> {
        unsafe { self.world.call(self.apply_application_write(reference, ApplicationWriteResult::Prefixes(facts))).await }
    }

    pub(super) async fn apply_application_dataset_model(&mut self, reference: &DataReference, model: ElementFacts) -> Result<()> {
        let input = ApplicationWriteResult::<std::iter::Empty<(u32, &view::Borrow)>>::Elements(&model);
        unsafe { self.world.call(self.apply_application_write(reference, input)).await }
    }

    async fn apply_application_write<'a, I>(
        &mut self, reference: &DataReference, incoming: ApplicationWriteResult<'a, I>,
    ) -> Result<()>
    where I: Iterator<Item = (u32, &'a view::Borrow)> + Clone {
        let strict = matches!(incoming, ApplicationWriteResult::Prefixes(_));
        let resource = view::resource_borrow_ref(&reference.data);
        let names = self.env.keys().cloned().collect::<Vec<_>>();
        let mut input = DatasetWriteFacts {
            bindings: names.len(), projected: if strict { 0 } else { reference.projection.len() },
            ..DatasetWriteFacts::default()
        };
        let mut cursor = DatasetWriteCursor { binding: 0, resource: 0, scope: 0, parent: 0,
            need: DatasetWriteNeed::Start, action: DatasetModelAction::Merge, precise: 0 };
        let mut written = None;
        let mut scopes = Vec::new();
        loop {
            cursor = unsafe { application_dataset_write_step(cursor, input) };
            match cursor.need {
                DatasetWriteNeed::Binding => input.resources = binding_element_count(&self.env[&names[cursor.binding]]),
                DatasetWriteNeed::Resource => {
                    let binding = written.as_ref().unwrap_or_else(|| &self.env[&names[cursor.binding]]);
                    scopes = binding_element_data(binding, cursor.resource).map_or_else(Vec::new, |data| {
                        self.application_element_scopes(&reference.sources, &resource, data, (&self.path, &self.env))
                    });
                    input.scopes = scopes.len();
                }
                DatasetWriteNeed::Scope => {
                    let (path, exact, _) = &scopes[cursor.scope];
                    input.parents = path.len();
                    input.exact = u32::from(*exact);
                    let binding = written.get_or_insert_with(|| self.env[&names[cursor.binding]].clone());
                    let mut data = binding_element_data_mut(binding, cursor.resource);
                    cursor = unsafe { application_dataset_write_step(cursor, input) };
                    while cursor.need == DatasetWriteNeed::Descend {
                        let parent = data.take().unwrap();
                        unsafe { self.world.call(self.expand_current_element_facts(parent)).await }?;
                        if cursor.action != DatasetModelAction::Merge {
                            input.minimum = parent.length.minimum();
                            input.maximum = parent.length.maximum();
                        }
                        data = model_data_mut(parent.elements.known_mut(), &path[cursor.parent]);
                        if strict { data = Some(data.unwrap()); }
                        input.present = u32::from(data.is_some());
                        cursor = unsafe { application_dataset_write_step(cursor, input) };
                    }
                    let Some(data) = data else { continue; };
                    match &incoming {
                        ApplicationWriteResult::Prefixes(facts) => {
                            let when = if cursor.action == DatasetModelAction::Replace { bounds::Clause::default() }
                                else { bounds::Clause::impossible() };
                            for (word, fact) in facts.clone() {
                                data.prefixes.field(word).union_restricted(fact, &when);
                            }
                        }
                        ApplicationWriteResult::Elements(model) => {
                            unsafe { self.world.call(self.publish_application_dataset_model(
                                reference, data, model, cursor, path.len(),
                            )).await }?;
                        }
                    }
                }
                DatasetWriteNeed::Commit => {
                    if let Some(binding) = written.take() {
                        self.env.insert(names[cursor.binding].clone(), binding);
                    }
                }
                DatasetWriteNeed::Complete => return Ok(()),
                DatasetWriteNeed::Start | DatasetWriteNeed::Descend |
                DatasetWriteNeed::Publish | DatasetWriteNeed::Discard => unreachable!(),
            }
        }
    }

    async fn publish_application_dataset_model(&mut self, reference: &DataReference, data: &mut Data,
        model: &ElementFacts, write: DatasetWriteCursor, parents: usize) -> Result<()> {
        if write.action == DatasetModelAction::Replace {
            data.elements = model.clone().map(
                &mut |value| self.capture_element_model(data, &reference.projection, *value, None),
                &mut |when| when,
            );
            return Ok(());
        }

        let incoming = unsafe { self.world.call(self.element_model(reference.element_layout().1, model,
            (&reference.residency, &reference.projection), self.scope.span())).await }?;
        let mut fresh = self.capture_element_model(data, &reference.projection, *incoming, None);
        if data.elements.known().is_none() {
            data.elements = ElementFacts::Known(unsafe { self.world.call(self.element_model(
                &data.ty, &data.elements, (&data.residency, &[]), self.scope.span())).await }?);
        }
        let stored = data.elements.known_mut().unwrap();
        if write.action == DatasetModelAction::Merge {
            let qualifier = if write.precise != 0 {
                bounds::Condition::constant(true)
            } else {
                bounds::Condition::default()
            };
            let selection = self.element_selection(reference.data.place.as_ref(), 1, parents, |_, _, _| {});
            let selected = qualifier.logical(
                selection.map(|selection| selection.condition()).unwrap_or_default(), false,
            );
            let incoming = fresh.clone();
            let original = self.projected_element_model(stored, &reference.projection);
            let previous = original.as_ref();
            fresh.join(previous.clone(), true, None);
            residency::select_elements(&mut fresh, &incoming, previous, &selected, parents + 1);
        }
        self.replace_element_model(stored, &reference.projection, *fresh);
        Ok(())
    }
}

// Each stored model is checked in its own existing element scope. Its local
// identities never become resources in an outer function's retained set.
impl Builder<'_> {
    pub(super) async fn require_element_return_borrows(&mut self,model:&returns::Returned,owned:&view::Borrow,span:Span)->Result<()> {
        async fn visit(builder:&mut Builder<'_>,model:&returns::Returned,owned:&view::Borrow,parents:&[usize],span:Span)->Result<()> {
            let value=builder.returned_storage(model);
            for path in view::resource_paths(&value.ty) {
                if let Some(data)=model_data(Some(model),&path){unsafe { builder.world.call(check(builder,data,owned,parents,span)).await }?;}
            }
            Ok(())
        }
        async fn check(builder:&mut Builder<'_>,data:&Data,owned:&view::Borrow,parents:&[usize],span:Span)->Result<()> {
            if !data.ownership.may_own()||data.length.maximum()==0{return Ok(());}
            let mut shifts=bounds::OutputBindings::new();
            for(depth,width)in parents.iter().enumerate(){for component in 0..*width {
                let id=if depth==0{ValueIdentity::ElementComponent(component)}else{ValueIdentity::ElementParent(depth-1,component)};
                shifts.insert(id,ValueIdentity::ElementParent(depth,component));
            }}
            let mut scoped=owned.output_bound(&shifts);
            let Some(elements)=data.elements.known()else{
                if unsafe { builder.world.call(builder.world.stored_borrows(&data.ty,builder.scope.source(),span,builder.scope.module(),builder.scope.imports(),false)).await }? && !matches!(data.elements,ElementFacts::Input(_)){
                    let proof={let mut component_proof=bounds::Proof::default();component_proof.set_view_borrow(0,view::Borrow::source(view::Source::Unresolved));component_proof};
                    builder.require_view_return_proof(&proof,scoped,span)?;
                }
                return Ok(());
            };
            for resource in view_contracts::resource_borrows(elements){scoped.union(&resource);}
            if let Some(value)=data.elements.known().and_then(returns::Returned::view_value) && value.ty.contains_borrows(){
                let mut proof=value.proof.borrow_state();proof.retain_view_borrows(&value.ty);
                builder.require_view_return_proof(&proof,scoped.clone(),span)?;
            }
            let mut nested=vec![elements.registers().len()];nested.extend_from_slice(parents);
            unsafe { builder.world.call(visit(builder,elements,&scoped,&nested,span)).await }
        }
        unsafe { self.world.call(visit(self,model,owned,&[],span)).await }
    }
}

impl Builder<'_> {
    // The stored root keeps the same resource's physical aliases in its Proof.
    // Element scope names describe that owner; they do not create another one.
    fn close_stored_resources(&self,model:&mut returns::Returned,original:&returns::Returned,bindings:&ElementBindings){
        let names=bindings.iter().filter_map(|(source,proof)|{
            matches!(source,ValueIdentity::ElementComponent(_)|ValueIdentity::ElementParent(..))
                .then(||proof.known_identity(0).map(|target|(*source,target))).flatten()
        }).collect::<bounds::OutputBindings>();
        let value=self.returned_storage(model);
        for path in view::resource_paths(&value.ty){if let(Some(data),Some(source))=(model_data_mut(Some(model),&path),model_data(Some(original),&path)){
            if data.ownership.may_own(){data.root.proof.set_view_borrow(0,view::resource_borrow(source).output_bound(&names));}
            let nested=element_scope_bindings(bindings,source.ty.components.len(),true);
            if let(Some(value),Some(original))=(data.elements.known_mut(),source.elements.known()){self.close_stored_resources(value,original,&nested);}
        }}
    }
}

impl Builder<'_>{
    pub(super) async fn element_model(&mut self,ty:&Ty,facts:&ElementFacts,location:(&residency::Residency,&[usize]),span:Span)->Result<Box<returns::Returned>> {
        Ok(match facts{
            ElementFacts::Unknown=>unsafe { self.world.call(self.unknown_element_model(ty,location)).await }?,
            ElementFacts::Input(when)=>{
                let mut paths=BTreeSet::new();residency::inputs(&location.0.under(&self.path),&mut paths);
                let mut result:Option<Box<returns::Returned>>=None;
                for input in paths{
                    let mut input=input.family();input.fields.push(residency::Part::Elements);
                    let Some((resource,_))=self.view_model.element_inputs.iter()
                        .filter(|(parent,_)|parent.parameter==input.parameter&&input.fields.starts_with(&parent.fields))
                        .max_by_key(|(parent,_)|parent.fields.len()).map(|(_,id)|*id)else{continue;};
                    let parameter=input.parameter;
                    let mut next=self.view_model.parameters.keys().filter_map(|id|match id{ValueIdentity::DatasetContent(p,r,component)if (*p,*r)==(parameter,resource)=>Some(component+1),_=>None}).max().unwrap_or(0);
                    let mut model=unsafe { self.world.call(self.unknown_element_model(ty,location)).await }?;
                    bind_element_input(self,&mut model,resource,&mut next,&mut ElementBindings::new(),&input);
                    residency::visit(&mut model,&mut input,&mut|data,input|data.residency=residency::Residency::input(input.model()));
                    if let Some(previous)=&mut result{previous.join(*model,true,None);}else{result=Some(model);}
                }
                let mut model=match result{Some(model)=>model,None=>unsafe { self.world.call(self.unknown_element_model(ty,location)).await }?};
                unsafe { self.world.call(contracts::mark_cleanup_model(self,&mut model,when.scope_element_indices(1),span)).await }?;model
            },
            ElementFacts::Known(model)=>model.clone(),
            ElementFacts::Cleanup(when)=>{
                let mut model=unsafe { self.world.call(self.unknown_element_model(ty,location)).await }?;
                unsafe { self.world.call(contracts::mark_cleanup_model(self,&mut model,when.scope_element_indices(1),span)).await }?;model
            },
            ElementFacts::Common(a,b)=>{let mut model=unsafe { self.world.call(self.element_model(ty,a,location,span)).await }?;model.join(*unsafe { self.world.call(self.element_model(ty,b,location,span)).await }?,true,None);model},
            ElementFacts::Selected(when, a, b) => {
                let mut model = unsafe { self.world.call(self.element_model(ty, a, location, span)).await }?;
                let other = unsafe { self.world.call(self.element_model(ty, b, location, span)).await }?;
                model.join_element(*other, when);
                model
            },
        })
    }
    pub(super) async fn normalize_element_facts(&mut self,value:&mut returns::Returned,span:Span)->Result<()> {
        match value{
            returns::Returned::Dataset(data)=>{
                if matches!(data.elements,ElementFacts::Common(..)|ElementFacts::Selected(..)){
                    data.elements=ElementFacts::Known(unsafe { self.world.call(self.element_model(&data.ty,&data.elements,(&data.residency,&[]),span)).await }?);
                }
                if let Some(model)=data.elements.known_mut(){unsafe { self.world.call(self.normalize_element_facts(model,span)).await }?;}
            },
            returns::Returned::OwnedValue(owner)=>for child in owner.payloads.iter_mut().flatten(){unsafe { self.world.call(self.normalize_element_facts(child,span)).await }?;},
            returns::Returned::Value(_)|returns::Returned::Unit=>{},
        }
        Ok(())
    }
}

impl Builder<'_>{
    pub(super) async fn expand_current_element_facts(&mut self,data:&mut Data)->Result<()> {
        match data.elements{
            ElementFacts::Input(_)|ElementFacts::Cleanup(_)|ElementFacts::Common(..)|ElementFacts::Selected(..)=>{
                data.elements=ElementFacts::Known(unsafe { self.world.call(self.element_model(&data.ty,&data.elements,(&data.residency,&[]),self.scope.span())).await }?);
            },
            ElementFacts::Unknown|ElementFacts::Known(_)=>{},
        }
        Ok(())
    }
}

// Physical construction for the original public contract wire.
crate::codec::contracts::codec!(DataPayload);

const _: () = {
    use crate::codec::ReadStatus;
    use crate::codec::contracts::{
        self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
    };
    #[repr(C)]
    struct Fields {
        root: Slot,
        ty: Slot,
        length: Slot,
        ownership: Slot,
        access: Slot,
        count: Slot,
        residency: Slot,
        layout: Slot,
        elements: Slot,
        prefixes: Slot,
    }
    #[repr(C)]
    struct Writer {
        root: WriteCallback,
        ty: WriteCallback,
        length: WriteCallback,
        ownership: WriteCallback,
        access: WriteCallback,
        count: WriteCallback,
        residency: WriteCallback,
        layout: WriteCallback,
        elements: WriteCallback,
        prefixes: WriteCallback,
    }
    #[repr(C)]
    struct Reader {
        root: ReadCallback,
        ty: ReadCallback,
        length: ReadCallback,
        ownership: ReadCallback,
        access: ReadCallback,
        count: ReadCallback,
        residency: ReadCallback,
        layout: ReadCallback,
        elements: ReadCallback,
        prefixes: ReadCallback,
    }
    unsafe extern "C" {
        #[link_name = "bootstrap.contract_codec::contract_write_data_payload"]
        fn write(output: Slot, fields: Fields, host: Writer);
        #[link_name = "bootstrap.contract_codec::contract_read_data_payload"]
        fn read(context: Slot, fields: Fields, host: Reader) -> ReadStatus;
    }
    impl Native for DataPayload {
        fn empty() -> Self {
            Self {
                root: <Value as Native>::empty(),
                ty: <Ty as Native>::empty(),
                length: <Value as Native>::empty(),
                ownership: <Ownership as Native>::empty(),
                access: <Access as Native>::empty(),
                count: <Option<u32> as Native>::empty(),
                residency: <residency::Residency as Native>::empty(),
                layout: <DataLayout as Native>::empty(),
                elements: <ElementFacts as Native>::empty(),
                prefixes: <prefix::Fields as Native>::empty(),
                place: None,
                initialization: None,
            }
        }
        unsafe fn write(&self, output: Slot) {
            unsafe {
                write(
                    output,
                    Fields {
                        root: contracts::address(&self.root).cast_mut(),
                        ty: contracts::address(&self.ty).cast_mut(),
                        length: contracts::address(&self.length).cast_mut(),
                        ownership: contracts::address(&self.ownership).cast_mut(),
                        access: contracts::address(&self.access).cast_mut(),
                        count: contracts::address(&self.count).cast_mut(),
                        residency: contracts::address(&self.residency).cast_mut(),
                        layout: contracts::address(&self.layout).cast_mut(),
                        elements: contracts::address(&self.elements).cast_mut(),
                        prefixes: contracts::address(&self.prefixes).cast_mut(),
                    },
                    Writer {
                        root: contracts::write_value::<Value>,
                        ty: contracts::write_value::<Ty>,
                        length: contracts::write_value::<Value>,
                        ownership: contracts::write_value::<Ownership>,
                        access: contracts::write_value::<Access>,
                        count: contracts::write_value::<Option<u32>>,
                        residency: contracts::write_value::<residency::Residency>,
                        layout: contracts::write_value::<DataLayout>,
                        elements: contracts::write_value::<ElementFacts>,
                        prefixes: contracts::write_value::<prefix::Fields>,
                    },
                )
            }
        }
        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            let status = unsafe {
                read(
                    context,
                    Fields {
                        root: contracts::slot(&mut output.root),
                        ty: contracts::slot(&mut output.ty),
                        length: contracts::slot(&mut output.length),
                        ownership: contracts::slot(&mut output.ownership),
                        access: contracts::slot(&mut output.access),
                        count: contracts::slot(&mut output.count),
                        residency: contracts::slot(&mut output.residency),
                        layout: contracts::slot(&mut output.layout),
                        elements: contracts::slot(&mut output.elements),
                        prefixes: contracts::slot(&mut output.prefixes),
                    },
                    Reader {
                        root: contracts::read_value::<Value>,
                        ty: contracts::read_value::<Ty>,
                        length: contracts::read_value::<Value>,
                        ownership: contracts::read_value::<Ownership>,
                        access: contracts::read_value::<Access>,
                        count: contracts::read_value::<Option<u32>>,
                        residency: contracts::read_value::<residency::Residency>,
                        layout: contracts::read_value::<DataLayout>,
                        elements: contracts::read_value::<ElementFacts>,
                        prefixes: contracts::read_value::<prefix::Fields>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            ReadStatus::Success
        }
    }
};

crate::codec::contracts::codec!(ElementFacts);

const _: () = {
    use crate::codec::ReadStatus;
    use crate::codec::contracts::{
        self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
    };
    #[repr(C)]
    struct Reader {
        unknown: ReadCallback,
        known: ReadCallback,
        cleanup: ReadCallback,
        common: ReadCallback,
        selected: ReadCallback,
        input: ReadCallback,
    }
    unsafe extern "C" fn build_unknown(_context: Slot, destination: Slot) -> ReadStatus {
        unsafe {
            *destination.cast::<ElementFacts>() = ElementFacts::Unknown;
        }
        ReadStatus::Success
    }
    unsafe extern "C" fn build_known(context: Slot, destination: Slot) -> ReadStatus {
        let mut value = <Box<returns::Returned> as Native>::empty();
        #[repr(C)]
        struct Fields {
            value: Slot,
        }
        #[repr(C)]
        struct Host {
            value: ReadCallback,
        }
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_read_element_facts_known"]
            fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
        }
        let status = unsafe {
            payload(
                context,
                Fields {
                    value: contracts::slot(&mut value),
                },
                Host {
                    value: contracts::read_value::<Box<returns::Returned>>,
                },
            )
        };
        if status != ReadStatus::Success {
            return status;
        }
        unsafe {
            *destination.cast::<ElementFacts>() = ElementFacts::Known(value);
        }
        ReadStatus::Success
    }
    unsafe extern "C" fn build_cleanup(context: Slot, destination: Slot) -> ReadStatus {
        let mut when = <bounds::Condition as Native>::empty();
        #[repr(C)]
        struct Fields {
            when: Slot,
        }
        #[repr(C)]
        struct Host {
            when: ReadCallback,
        }
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_read_element_facts_cleanup"]
            fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
        }
        let status = unsafe {
            payload(
                context,
                Fields {
                    when: contracts::slot(&mut when),
                },
                Host {
                    when: contracts::read_value::<bounds::Condition>,
                },
            )
        };
        if status != ReadStatus::Success {
            return status;
        }
        unsafe {
            *destination.cast::<ElementFacts>() = ElementFacts::Cleanup(when);
        }
        ReadStatus::Success
    }
    unsafe extern "C" fn build_common(context: Slot, destination: Slot) -> ReadStatus {
        let mut a = <Box<ElementFacts> as Native>::empty();
        let mut b = <Box<ElementFacts> as Native>::empty();
        #[repr(C)]
        struct Fields {
            a: Slot,
            b: Slot,
        }
        #[repr(C)]
        struct Host {
            a: ReadCallback,
            b: ReadCallback,
        }
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_read_element_facts_common"]
            fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
        }
        let status = unsafe {
            payload(
                context,
                Fields {
                    a: contracts::slot(&mut a),
                    b: contracts::slot(&mut b),
                },
                Host {
                    a: contracts::read_value::<Box<ElementFacts>>,
                    b: contracts::read_value::<Box<ElementFacts>>,
                },
            )
        };
        if status != ReadStatus::Success {
            return status;
        }
        unsafe {
            *destination.cast::<ElementFacts>() = ElementFacts::Common(a, b);
        }
        ReadStatus::Success
    }
    unsafe extern "C" fn build_selected(context: Slot, destination: Slot) -> ReadStatus {
        let mut when = <Box<bounds::Condition> as Native>::empty();
        let mut a = <Box<ElementFacts> as Native>::empty();
        let mut b = <Box<ElementFacts> as Native>::empty();
        #[repr(C)]
        struct Fields {
            when: Slot,
            a: Slot,
            b: Slot,
        }
        #[repr(C)]
        struct Host {
            when: ReadCallback,
            a: ReadCallback,
            b: ReadCallback,
        }
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_read_element_facts_selected"]
            fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
        }
        let status = unsafe {
            payload(
                context,
                Fields {
                    when: contracts::slot(&mut when),
                    a: contracts::slot(&mut a),
                    b: contracts::slot(&mut b),
                },
                Host {
                    when: contracts::read_value::<Box<bounds::Condition>>,
                    a: contracts::read_value::<Box<ElementFacts>>,
                    b: contracts::read_value::<Box<ElementFacts>>,
                },
            )
        };
        if status != ReadStatus::Success {
            return status;
        }
        unsafe {
            *destination.cast::<ElementFacts>() = ElementFacts::Selected(when, a, b);
        }
        ReadStatus::Success
    }
    unsafe extern "C" fn build_input(context: Slot, destination: Slot) -> ReadStatus {
        let mut when = <bounds::Condition as Native>::empty();
        #[repr(C)]
        struct Fields {
            when: Slot,
        }
        #[repr(C)]
        struct Host {
            when: ReadCallback,
        }
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_read_element_facts_input"]
            fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
        }
        let status = unsafe {
            payload(
                context,
                Fields {
                    when: contracts::slot(&mut when),
                },
                Host {
                    when: contracts::read_value::<bounds::Condition>,
                },
            )
        };
        if status != ReadStatus::Success {
            return status;
        }
        unsafe {
            *destination.cast::<ElementFacts>() = ElementFacts::Input(when);
        }
        ReadStatus::Success
    }
    unsafe extern "C" {
        #[link_name = "bootstrap.contract_codec::contract_read_element_facts"]
        fn read(
            input: contracts::Bytes,
            position: *mut usize,
            context: Slot,
            output: Slot,
            host: Reader,
        ) -> ReadStatus;
    }
    impl Native for ElementFacts {
        fn empty() -> Self {
            Self::Unknown
        }
        unsafe fn write(&self, destination: Slot) {
            match self {
                Self::Unknown => {
                    unsafe extern "C" {
                        #[link_name = "bootstrap.contract_codec::contract_write_element_facts_unknown"]
                        fn write(
                            output: Slot,
                            append: unsafe extern "C" fn(Slot, *const u8, usize),
                        );
                    }
                    unsafe { write(destination, contracts::append) }
                }
                Self::Known(value) => {
                    #[repr(C)]
                    struct Fields {
                        value: Slot,
                    }
                    #[repr(C)]
                    struct Host {
                        value: WriteCallback,
                    }
                    unsafe extern "C" {
                        #[link_name = "bootstrap.contract_codec::contract_write_element_facts_known"]
                        fn write(
                            output: Slot,
                            fields: Fields,
                            host: Host,
                            append: unsafe extern "C" fn(Slot, *const u8, usize),
                        );
                    }
                    unsafe {
                        write(
                            destination,
                            Fields {
                                value: contracts::address(value).cast_mut(),
                            },
                            Host {
                                value: contracts::write_value::<Box<returns::Returned>>,
                            },
                            contracts::append,
                        )
                    }
                }
                Self::Cleanup(when) => {
                    #[repr(C)]
                    struct Fields {
                        when: Slot,
                    }
                    #[repr(C)]
                    struct Host {
                        when: WriteCallback,
                    }
                    unsafe extern "C" {
                        #[link_name = "bootstrap.contract_codec::contract_write_element_facts_cleanup"]
                        fn write(
                            output: Slot,
                            fields: Fields,
                            host: Host,
                            append: unsafe extern "C" fn(Slot, *const u8, usize),
                        );
                    }
                    unsafe {
                        write(
                            destination,
                            Fields {
                                when: contracts::address(when).cast_mut(),
                            },
                            Host {
                                when: contracts::write_value::<bounds::Condition>,
                            },
                            contracts::append,
                        )
                    }
                }
                Self::Common(a, b) => {
                    #[repr(C)]
                    struct Fields {
                        a: Slot,
                        b: Slot,
                    }
                    #[repr(C)]
                    struct Host {
                        a: WriteCallback,
                        b: WriteCallback,
                    }
                    unsafe extern "C" {
                        #[link_name = "bootstrap.contract_codec::contract_write_element_facts_common"]
                        fn write(
                            output: Slot,
                            fields: Fields,
                            host: Host,
                            append: unsafe extern "C" fn(Slot, *const u8, usize),
                        );
                    }
                    unsafe {
                        write(
                            destination,
                            Fields {
                                a: contracts::address(a).cast_mut(),
                                b: contracts::address(b).cast_mut(),
                            },
                            Host {
                                a: contracts::write_value::<Box<ElementFacts>>,
                                b: contracts::write_value::<Box<ElementFacts>>,
                            },
                            contracts::append,
                        )
                    }
                }
                Self::Selected(when, a, b) => {
                    #[repr(C)]
                    struct Fields {
                        when: Slot,
                        a: Slot,
                        b: Slot,
                    }
                    #[repr(C)]
                    struct Host {
                        when: WriteCallback,
                        a: WriteCallback,
                        b: WriteCallback,
                    }
                    unsafe extern "C" {
                        #[link_name = "bootstrap.contract_codec::contract_write_element_facts_selected"]
                        fn write(
                            output: Slot,
                            fields: Fields,
                            host: Host,
                            append: unsafe extern "C" fn(Slot, *const u8, usize),
                        );
                    }
                    unsafe {
                        write(
                            destination,
                            Fields {
                                when: contracts::address(when).cast_mut(),
                                a: contracts::address(a).cast_mut(),
                                b: contracts::address(b).cast_mut(),
                            },
                            Host {
                                when: contracts::write_value::<Box<bounds::Condition>>,
                                a: contracts::write_value::<Box<ElementFacts>>,
                                b: contracts::write_value::<Box<ElementFacts>>,
                            },
                            contracts::append,
                        )
                    }
                }
                Self::Input(when) => {
                    #[repr(C)]
                    struct Fields {
                        when: Slot,
                    }
                    #[repr(C)]
                    struct Host {
                        when: WriteCallback,
                    }
                    unsafe extern "C" {
                        #[link_name = "bootstrap.contract_codec::contract_write_element_facts_input"]
                        fn write(
                            output: Slot,
                            fields: Fields,
                            host: Host,
                            append: unsafe extern "C" fn(Slot, *const u8, usize),
                        );
                    }
                    unsafe {
                        write(
                            destination,
                            Fields {
                                when: contracts::address(when).cast_mut(),
                            },
                            Host {
                                when: contracts::write_value::<bounds::Condition>,
                            },
                            contracts::append,
                        )
                    }
                }
            }
        }
        unsafe fn read(context: Slot, destination: &mut Self) -> ReadStatus {
            let (bytes, position) = unsafe { contracts::input(context) };
            unsafe {
                read(
                    bytes,
                    position,
                    context,
                    contracts::slot(destination),
                    Reader {
                        unknown: build_unknown,
                        known: build_known,
                        cleanup: build_cleanup,
                        common: build_common,
                        selected: build_selected,
                        input: build_input,
                    },
                )
            }
        }
    }
};

crate::codec::contracts::codec!(DataLayout);

const _: () = {
    use crate::codec::ReadStatus;
    use crate::codec::contracts::{
        self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
    };
    #[repr(C)]
    struct Reader {
        declared: ReadCallback,
        parameter: ReadCallback,
    }
    unsafe extern "C" fn build_declared(_context: Slot, destination: Slot) -> ReadStatus {
        unsafe {
            *destination.cast::<DataLayout>() = DataLayout::Declared;
        }
        ReadStatus::Success
    }
    unsafe extern "C" fn build_parameter(context: Slot, destination: Slot) -> ReadStatus {
        let mut parameter = <usize as Native>::empty();
        let mut stride = <Value as Native>::empty();
        let mut offset = <Value as Native>::empty();
        #[repr(C)]
        struct Fields {
            parameter: Slot,
            stride: Slot,
            offset: Slot,
        }
        #[repr(C)]
        struct Host {
            parameter: ReadCallback,
            stride: ReadCallback,
            offset: ReadCallback,
        }
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_read_data_layout_parameter"]
            fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
        }
        let status = unsafe {
            payload(
                context,
                Fields {
                    parameter: contracts::slot(&mut parameter),
                    stride: contracts::slot(&mut stride),
                    offset: contracts::slot(&mut offset),
                },
                Host {
                    parameter: contracts::read_value::<usize>,
                    stride: contracts::read_value::<Value>,
                    offset: contracts::read_value::<Value>,
                },
            )
        };
        if status != ReadStatus::Success {
            return status;
        }
        unsafe {
            *destination.cast::<DataLayout>() = DataLayout::Parameter {
                parameter,
                stride,
                offset,
            };
        }
        ReadStatus::Success
    }
    unsafe extern "C" {
        #[link_name = "bootstrap.contract_codec::contract_read_data_layout"]
        fn read(
            input: contracts::Bytes,
            position: *mut usize,
            context: Slot,
            output: Slot,
            host: Reader,
        ) -> ReadStatus;
    }
    impl Native for DataLayout {
        fn empty() -> Self {
            Self::Declared
        }
        unsafe fn write(&self, destination: Slot) {
            match self {
                Self::Declared => {
                    unsafe extern "C" {
                        #[link_name = "bootstrap.contract_codec::contract_write_data_layout_declared"]
                        fn write(
                            output: Slot,
                            append: unsafe extern "C" fn(Slot, *const u8, usize),
                        );
                    }
                    unsafe { write(destination, contracts::append) }
                }
                Self::Parameter {
                    parameter,
                    stride,
                    offset,
                } => {
                    #[repr(C)]
                    struct Fields {
                        parameter: Slot,
                        stride: Slot,
                        offset: Slot,
                    }
                    #[repr(C)]
                    struct Host {
                        parameter: WriteCallback,
                        stride: WriteCallback,
                        offset: WriteCallback,
                    }
                    unsafe extern "C" {
                        #[link_name = "bootstrap.contract_codec::contract_write_data_layout_parameter"]
                        fn write(
                            output: Slot,
                            fields: Fields,
                            host: Host,
                            append: unsafe extern "C" fn(Slot, *const u8, usize),
                        );
                    }
                    unsafe {
                        write(
                            destination,
                            Fields {
                                parameter: contracts::address(parameter).cast_mut(),
                                stride: contracts::address(stride).cast_mut(),
                                offset: contracts::address(offset).cast_mut(),
                            },
                            Host {
                                parameter: contracts::write_value::<usize>,
                                stride: contracts::write_value::<Value>,
                                offset: contracts::write_value::<Value>,
                            },
                            contracts::append,
                        )
                    }
                }
            }
        }
        unsafe fn read(context: Slot, destination: &mut Self) -> ReadStatus {
            let (bytes, position) = unsafe { contracts::input(context) };
            unsafe {
                read(
                    bytes,
                    position,
                    context,
                    contracts::slot(destination),
                    Reader {
                        declared: build_declared,
                        parameter: build_parameter,
                    },
                )
            }
        }
    }
};

crate::codec::contracts::codec!(Ownership);

const _: () = {
    use crate::codec::ReadStatus;
    use crate::codec::contracts::{self, Native, Read as ReadCallback, Slot};
    #[repr(C)]
    struct Reader {
        owned: ReadCallback,
        borrowed: ReadCallback,
        moved: ReadCallback,
    }
    unsafe extern "C" fn build_owned(_context: Slot, destination: Slot) -> ReadStatus {
        unsafe {
            *destination.cast::<Ownership>() = Ownership::Owned;
        }
        ReadStatus::Success
    }
    unsafe extern "C" fn build_borrowed(_context: Slot, destination: Slot) -> ReadStatus {
        unsafe {
            *destination.cast::<Ownership>() = Ownership::Borrowed;
        }
        ReadStatus::Success
    }
    unsafe extern "C" fn build_moved(_context: Slot, destination: Slot) -> ReadStatus {
        unsafe {
            *destination.cast::<Ownership>() = Ownership::Moved;
        }
        ReadStatus::Success
    }
    unsafe extern "C" {
        #[link_name = "bootstrap.contract_codec::contract_read_ownership"]
        fn read(
            input: contracts::Bytes,
            position: *mut usize,
            context: Slot,
            output: Slot,
            host: Reader,
        ) -> ReadStatus;
    }
    impl Native for Ownership {
        fn empty() -> Self {
            Self::Owned
        }
        unsafe fn write(&self, destination: Slot) {
            match self {
                Self::Owned => {
                    unsafe extern "C" {
                        #[link_name = "bootstrap.contract_codec::contract_write_ownership_owned"]
                        fn write(
                            output: Slot,
                            append: unsafe extern "C" fn(Slot, *const u8, usize),
                        );
                    }
                    unsafe { write(destination, contracts::append) }
                }
                Self::Borrowed => {
                    unsafe extern "C" {
                        #[link_name = "bootstrap.contract_codec::contract_write_ownership_borrowed"]
                        fn write(
                            output: Slot,
                            append: unsafe extern "C" fn(Slot, *const u8, usize),
                        );
                    }
                    unsafe { write(destination, contracts::append) }
                }
                Self::Moved => {
                    unsafe extern "C" {
                        #[link_name = "bootstrap.contract_codec::contract_write_ownership_moved"]
                        fn write(
                            output: Slot,
                            append: unsafe extern "C" fn(Slot, *const u8, usize),
                        );
                    }
                    unsafe { write(destination, contracts::append) }
                }
                Self::Conditional(_) => {
                    unsafe extern "C" {
                        #[link_name = "bootstrap.contract_codec::contract_write_ownership_owned"]
                        fn write(
                            output: Slot,
                            append: unsafe extern "C" fn(Slot, *const u8, usize),
                        );
                    }
                    unsafe { write(destination, contracts::append) }
                }
            }
        }
        unsafe fn read(context: Slot, destination: &mut Self) -> ReadStatus {
            let (bytes, position) = unsafe { contracts::input(context) };
            unsafe {
                read(
                    bytes,
                    position,
                    context,
                    contracts::slot(destination),
                    Reader {
                        owned: build_owned,
                        borrowed: build_borrowed,
                        moved: build_moved,
                    },
                )
            }
        }
    }
};
