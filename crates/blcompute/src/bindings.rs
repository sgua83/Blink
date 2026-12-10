//! 域关系随实际数据所有权移动；宿主取出可写存储就放弃关系。
use crate::application::FrameArguments;
use crate::{Result, error};
use blanguage::ir::{ElementRange, ElementFact, ExecutionPlan, PrefixCount, PrefixRelation, ProgramInterface, Scalar};
use std::{
    borrow::Cow,
    ffi::c_void,
    collections::{BTreeMap, BTreeSet},
    ops::{Deref, DerefMut},
    sync::Arc,
};

/// 只读身份与绑定由存储所有者提供；原生执行入口仍只接受各自具体存储类型。
pub trait DomainStorage: Sized {
    #[doc(hidden)]
    fn read_identity(&self) -> Option<usize>;
    #[doc(hidden)]
    fn read_binding(&self) -> Option<Self>;
    #[doc(hidden)]
    fn element_count(&self) -> u32;
}
impl DomainStorage for crate::Dataset {
    fn element_count(&self) -> u32 { self.count() }
    fn read_identity(&self) -> Option<usize> {
        None
    }
    fn read_binding(&self) -> Option<Self> {
        None
    }
}

unsafe extern "C" {
    #[link_name = "codec.type_layout::freeze_domain_bindings"]
    fn freeze_domain_bindings(indices: *const usize, count: usize, slots: usize, context: *mut c_void,
        freeze: unsafe extern "C" fn(*mut c_void, usize) -> *mut c_void) -> crate::views::DatasetBindingError;
}
// 运行期引用原物理存储及其中的实际数据字段；IR中的domain仍是逻辑参数索引。
#[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
pub enum DomainRelation {
    Prefix {
    /// 当前原datasets中的实际槽索引；在Frame中就是原句柄。
    domain: usize,
    /// 完整记录内选中字段的字节偏移和声明类型字节数。
    offset: u32,
    bytes: u32,
    /// count.binding同样索引原datasets，count.word是记录内字节偏移。
    count: PrefixCount,
    },
    Element(ElementRange),
}
impl DomainRelation {
    pub fn domain(&self) -> usize {
        match self { Self::Prefix { domain, .. } => *domain, Self::Element(range) => range.binding }
    }
    pub(crate) fn references(&self, binding: usize) -> bool {
        self.domain() == binding
            || matches!(self, Self::Prefix { count, .. } if count.binding == binding)
    }
    /// 已移出的关系仅重绑索引；原区间存储随同一关系移动。
    pub(crate) fn into_mapped(self, binding: impl Fn(usize) -> Option<usize>) -> Option<Self> {
        Some(match self {
            Self::Prefix { domain, offset, bytes, count } => Self::Prefix {
                domain: binding(domain)?, offset, bytes,
                count: PrefixCount { binding: binding(count.binding)?, word: count.word },
            },
            Self::Element(range) => Self::Element(ElementRange { binding: binding(range.binding)?, ..range }),
        })
    }
    fn write_dependency(&self) -> (usize, u32, u32) {
        match self {
            Self::Prefix { count, .. } => (count.binding, count.word, 4),
            Self::Element(range) => (range.binding, range.offset, range.scalar.size()),
        }
    }
    pub(crate) fn address_written(&self, binding: usize, offset: u64, bytes: u32, stride: u64, count: u32, record_stride: u32, records: u32) -> bool {
        let (owner, field, width) = self.write_dependency();
        let (field_stride, field_count) = match self {
            Self::Prefix { .. } => (0, 1),
            Self::Element(_) => (record_stride, records),
        };
        owner == binding && unsafe {
            domain_write_intersects(
                DomainFieldSpans { offset: field, bytes: width, stride: field_stride, count: field_count },
                DomainWriteSpans { offset, stride, bytes, count },
            )
        }
    }
}

#[repr(C)]
struct DomainFieldSpans {
    offset: u32,
    bytes: u32,
    stride: u32,
    count: u32,
}

#[repr(C)]
struct DomainWriteSpans {
    offset: u64,
    stride: u64,
    bytes: u32,
    count: u32,
}

unsafe extern "C" {
    #[link_name = "codec.scalar_ranges::domain_write_intersects"]
    fn domain_write_intersects(field: DomainFieldSpans, write: DomainWriteSpans) -> bool;
}

pub struct DomainBindings<D> {
    pub(crate) datasets: Vec<D>,
    pub(crate) domains: DomainRelations,
}

/// 范围借用同阶段的输入事实，发生本地变更时取得自有关系容器。
pub(crate) enum DomainRelations {
    Owned(Vec<DomainRelation>),
    Shared(Arc<Vec<DomainRelation>>),
}

impl Default for DomainRelations {
    fn default() -> Self { Self::Owned(Vec::new()) }
}

impl Deref for DomainRelations {
    type Target = Vec<DomainRelation>;
    fn deref(&self) -> &Self::Target {
        match self {
            Self::Owned(domains) => domains,
            Self::Shared(domains) => domains,
        }
    }
}

impl DerefMut for DomainRelations {
    fn deref_mut(&mut self) -> &mut Self::Target {
        if let Self::Shared(domains) = self && Arc::get_mut(domains).is_none() {
            *self = Self::Owned((**domains).clone());
        }
        match self {
            Self::Owned(domains) => domains,
            Self::Shared(domains) => Arc::make_mut(domains),
        }
    }
}

impl Extend<DomainRelation> for DomainRelations {
    fn extend<T: IntoIterator<Item = DomainRelation>>(&mut self, items: T) {
        let mut items = items.into_iter().peekable();
        if items.peek().is_some() {
            self.deref_mut().extend(items);
        }
    }
}

impl DomainRelations {
    pub(crate) fn share(&mut self) -> Option<&Arc<Vec<DomainRelation>>> {
        if let Self::Owned(domains) = self && !domains.is_empty() {
            *self = Self::Shared(Arc::new(std::mem::take(domains)));
        }
        match self {
            Self::Shared(domains) if !domains.is_empty() => Some(domains),
            _ => None,
        }
    }

    pub(crate) fn into_vec(self) -> Vec<DomainRelation> {
        match self {
            Self::Owned(domains) => domains,
            Self::Shared(domains) => Arc::unwrap_or_clone(domains),
        }
    }

    pub(crate) fn retain(&mut self, keep: impl Fn(&DomainRelation) -> bool) {
        match self {
            Self::Owned(domains) => domains.retain(keep),
            Self::Shared(shared) => {
                if let Some(domains) = Arc::get_mut(shared) {
                    domains.retain(keep);
                } else if !shared.iter().all(&keep) {
                    *self = Self::Owned(shared.iter().filter(|relation| keep(relation)).cloned().collect());
                }
            }
        }
    }

    pub(crate) fn sort_unique(&mut self) {
        self.normalize(true);
    }

    fn sort(&mut self) {
        self.normalize(false);
    }

    fn normalize(&mut self, unique: bool) {
        let count = self.len();
        let mut input = DomainOrderInput { domains: self, scratch: Vec::new() };
        let host = DomainOrderHost {
            context: std::ptr::from_mut(&mut input).cast(), prefix: order_prefix, range: order_range,
            interval: domain_interval, allocate: allocate_domain_order, exchange: exchange_domain_rows,
            truncate: truncate_domain_rows,
        };
        unsafe { order_domain_relations(count, u32::from(unique), host); }
    }
}

struct DomainOrderInput<'a> {
    domains: &'a mut DomainRelations,
    scratch: Vec<usize>,
}

#[repr(C)]
struct DomainOrderHost {
    context: *mut std::ffi::c_void,
    prefix: unsafe extern "C" fn(DomainAddress, usize) -> DomainPrefix,
    range: unsafe extern "C" fn(DomainAddress, usize) -> DomainRangeFact,
    interval: unsafe extern "C" fn(DomainAddress, usize) -> DomainInterval,
    allocate: unsafe extern "C" fn(*mut std::ffi::c_void, usize) -> *mut usize,
    exchange: unsafe extern "C" fn(*mut std::ffi::c_void, usize, usize),
    truncate: unsafe extern "C" fn(*mut std::ffi::c_void, usize),
}

unsafe extern "C" {
    #[link_name = "codec.type_layout::order_domain_relations"]
    fn order_domain_relations(count: usize, unique: u32, host: DomainOrderHost);
}

unsafe extern "C" fn order_prefix(address: DomainAddress, index: usize) -> DomainPrefix {
    let input = unsafe { &*address.cast::<DomainOrderInput<'_>>() };
    prefix_fact(&input.domains[index])
}

unsafe extern "C" fn order_range(address: DomainAddress, index: usize) -> DomainRangeFact {
    let input = unsafe { &*address.cast::<DomainOrderInput<'_>>() };
    range_fact(&input.domains[index])
}

unsafe extern "C" fn allocate_domain_order(address: *mut std::ffi::c_void, count: usize) -> *mut usize {
    let input = unsafe { &mut *address.cast::<DomainOrderInput<'_>>() };
    input.scratch.resize(count, 0);
    input.scratch.as_mut_ptr()
}

unsafe extern "C" fn exchange_domain_rows(address: *mut std::ffi::c_void, left: usize, right: usize) {
    let input = unsafe { &mut *address.cast::<DomainOrderInput<'_>>() };
    input.domains.swap(left, right);
}

unsafe extern "C" fn truncate_domain_rows(address: *mut std::ffi::c_void, kept: usize) {
    let input = unsafe { &mut *address.cast::<DomainOrderInput<'_>>() };
    input.domains.truncate(kept);
}

#[derive(Clone, Copy)]
pub(crate) enum StorageSlots<'a> {
    Direct,
    Frame(&'a FrameArguments<'a>),
}

impl StorageSlots<'_> {
    pub(crate) fn location(self, logical: usize) -> (usize, u32) {
        match self {
            Self::Direct => (logical, 0),
            Self::Frame(arguments) => arguments.location(logical),
        }
    }

    pub(crate) fn original(self, logical: usize) -> (usize, u32) {
        match self {
            Self::Direct => (logical, 0),
            Self::Frame(arguments) => arguments.original(logical),
        }
    }

    fn selected(self, original: usize) -> Option<usize> {
        match self {
            Self::Direct => Some(original),
            Self::Frame(arguments) => arguments.selected(original),
        }
    }
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
struct DomainAlias {
    key: u64,
    entry: usize,
}

#[repr(C)]
struct DomainAliasTable {
    data: *const DomainAlias,
    count: usize,
}

unsafe extern "C" {
    #[link_name = "codec.type_layout::domain_alias_capacity"]
    fn domain_alias_capacity(count: usize) -> usize;
    #[link_name = "codec.type_layout::record_domain_alias"]
    fn record_domain_alias(table: DomainAliasTable, identity: usize, source: usize) -> usize;
    #[link_name = "codec.type_layout::resolve_domain_alias"]
    fn resolve_domain_alias(table: DomainAliasTable, identity: usize, missing: usize) -> usize;
}

fn alias_table(aliases: &[DomainAlias]) -> DomainAliasTable {
    DomainAliasTable { data: aliases.as_ptr(), count: aliases.len() }
}

struct RelationTargets<'a, D, T> {
    datasets: &'a [D],
    positions: Vec<Vec<T>>,
    aliases: Vec<DomainAlias>,
}

impl<'a, D: DomainStorage, T> RelationTargets<'a, D, T> {
    fn new(datasets: &'a [D], count: usize, targets: impl Iterator<Item = (usize, T)>) -> Self {
        let mut positions: Vec<_> = datasets.iter().map(|_| Vec::new()).collect();
        let mut aliases = Vec::new();
        for (old, target) in targets {
            let mut source = old;
            if let Some(identity) = datasets[old].read_identity() {
                if aliases.is_empty() {
                    let slots = unsafe { domain_alias_capacity(count.min(datasets.len())) };
                    aliases.resize(slots, DomainAlias::default());
                }
                let table = DomainAliasTable { data: aliases.as_mut_ptr(), count: aliases.len() };
                source = unsafe { record_domain_alias(table, identity, old) };
            }
            positions[source].push(target);
        }
        Self { datasets, positions, aliases }
    }

    fn source(&self, old: usize) -> Option<usize> {
        let source = match self.datasets[old].read_identity() {
            Some(identity) => unsafe { resolve_domain_alias(alias_table(&self.aliases), identity, self.datasets.len()) },
            None => old,
        };
        (!self.positions.get(source)?.is_empty()).then_some(source)
    }
}

#[repr(C)]
struct FrameInputField {
    binding: usize,
    start: u32,
    bytes: u32,
}

impl<D> From<Vec<D>> for DomainBindings<D> {
    fn from(datasets: Vec<D>) -> Self {
        Self {
            datasets,
            domains: DomainRelations::default(),
        }
    }
}
impl<D> DomainBindings<D> {
    /// 合并独立存储与其域关系，不复制记录或签发新的计数关系。
    pub fn join(parts: impl IntoIterator<Item = Self>) -> Self {
        let mut joined = Vec::new().into();
        for part in parts {
            Self::append(&mut joined, part);
        }
        joined
    }
    pub(crate) fn append(&mut self, other: Self) {
        let offset = self.datasets.len();
        if offset == 0 {
            *self = other;
            return;
        }
        self.datasets.extend(other.datasets);
        self.domains.extend(other.domains.into_vec().into_iter().map(|r| r.into_mapped(|binding| Some(binding + offset)).unwrap()));
    }
    /// 共享借用原数据槽Vec，len包含已初始化空槽，capacity以D槽数计。
    /// 槽容量不包含元素内部拥有的载荷、分配器开销或OS页；零尺寸D不占槽字节。
    pub fn datasets(&self) -> &Vec<D> {
        &self.datasets
    }
    /// 借用原有效域关系Vec；len是当前关系数，capacity是可用关系槽数。
    /// 预留容量不产生关系或数据所有权；查询不复制、发布或重建关系。
    pub fn domain_relations(&self) -> &Vec<DomainRelation> {
        &self.domains
    }
    /// 取出存储后，宿主可任意改写；已有有效域不再随之交付。
    pub fn into_datasets(self) -> Vec<D> {
        self.datasets
    }
    pub(crate) fn freeze_with<F: FnMut(D) -> Result<D>>(
        mut self, bindings: &[usize], mut freeze: F,
    ) -> Result<Self> {
        unsafe extern "C" fn apply<D, F: FnMut(D) -> Result<D>>(context: *mut c_void, index: usize) -> *mut c_void {
            let (datasets, freeze) = unsafe { &mut *context.cast::<(&mut Vec<D>, &mut F)>() };
            let end = datasets.len() - 1;
            let data = datasets.swap_remove(index);
            freeze(data).map(|frozen| {
                datasets.push(frozen);
                datasets.swap(index, end);
            }).err().map_or(std::ptr::null_mut(), crate::application::abi::store_host_error)
        }
        let slots = self.datasets.len();
        let mut context = (&mut self.datasets, &mut freeze);
        let result = unsafe { freeze_domain_bindings(bindings.as_ptr(), bindings.len(), slots,
            std::ptr::from_mut(&mut context).cast(), apply::<D, F>) };
        result.into_result()?;
        Ok(self)
    }
    /// order 索引本次所有旧绑定与按顺序追加的新绑定；不允许产生可写别名。
    pub fn rebind(mut self, order: &[usize], additional: Vec<D>) -> Result<Self>
    where
        D: DomainStorage,
    {
        self.remap(order, additional)?;
        Ok(self)
    }
    /// 唯一存储只移动一次，冻结存储可共享；每个部分只持有自己实际绑定的关系。
    pub fn partition(mut self, groups: &[&[usize]]) -> Result<Vec<Self>>
    where
        D: DomainStorage,
    {
        let mut parts: Vec<_> = groups.iter()
            .map(|group| Self::from(Vec::with_capacity(group.len())))
            .collect();
        self.remap_into(groups, Vec::new(), &mut parts)?;
        Ok(parts)
    }
    pub(crate) fn remap(&mut self, order: &[usize], additional: Vec<D>) -> Result<()>
    where
        D: DomainStorage,
    {
        let mut result = Self::from(Vec::with_capacity(order.len()));
        self.remap_into(&[order], additional, std::slice::from_mut(&mut result))?;
        *self = result;
        Ok(())
    }
    fn remap_into(&mut self, groups: &[&[usize]], additional: Vec<D>, parts: &mut [Self]) -> Result<()>
    where
        D: DomainStorage,
    {
        let total = self.datasets.len() + additional.len();
        let mut remaining = vec![0usize; total];
        let group_input = DomainRemapGroups { data: groups.as_ptr().cast(), count: groups.len(), group: remap_group };
        let counts = DomainRemapSpan { data: remaining.as_mut_ptr().cast(), count: total };
        if !unsafe { count_domain_destinations(group_input, counts) } {
            return Err(error("域绑定重排索引越界"));
        }
        self.datasets.extend(additional);
        let relations = std::mem::take(&mut self.domains).into_vec();
        let count = groups.iter().map(|group| group.len()).sum();
        if !relations.is_empty() && count != 0 {
            let destinations = groups.iter().enumerate().flat_map(|(part, group)| {
                group.iter().copied().enumerate().map(move |(slot, old)| (old, DomainDestination { part, slot }))
            });
            let targets = RelationTargets::new(&self.datasets, count, destinations);
            let mut relations = DomainRelations::Owned(relations.into_iter()
                .filter_map(|relation| relation.into_mapped(|old| targets.source(old))).collect());
            relations.sort_unique();
            let host_count = relations.len();
            let mut routing = DomainRoutingInput { relations: &mut relations, positions: &targets.positions, parts };
            let host = DomainRoutingHost {
                context: std::ptr::from_mut(&mut routing).cast(), relation: remap_relation::<D>,
                destinations: remap_destinations::<D>, prefix: remap_prefix::<D>, element: remap_element::<D>,
            };
            unsafe { route_domain_relations(host_count, host); }
        }
        let slots = std::mem::take(&mut self.datasets).into_iter().map(Some).collect();
        let mut transfer = DomainTransfer { slots, parts };
        if !unsafe { transfer_domain_destinations(group_input, remaining.as_mut_ptr(),
            std::ptr::from_mut(&mut transfer).cast(), deliver_domain_storage::<D>) } {
            return Err(error("域绑定重排不能重复可写存储"));
        }
        for part in parts {
            part.domains.sort();
        }
        Ok(())
    }

    pub(crate) fn completed(&mut self, program: &ExecutionPlan) where D: DomainStorage {
        invalidate(&mut self.domains, &program.write_regions, StorageSlots::Direct);
        produce(&mut self.domains, program, |index| (index, 0),
            |target| self.datasets[target].element_count());
    }
    /// 将真实生产者的共同字段保证并入本组原关系，不读取或修改载荷。
    ///
    /// # Safety
    /// binding是本组当前实际存储，offset／Scalar对应其真实标量字段。
    /// 全部元素已经初始化，值同时满足所声明的有序闭区间并集及原始固定位；非空存储不能交空集。
    /// 区间须为该Scalar的有效有序数值编码，端点及区间次序保持其原规范；固定位仅用于整数，value只含mask内该Scalar有效位。
    /// 保证来自编译器证明或调用者信任的真实实现，不能仅从任意字节推定。
    /// 实际写已完成或由原存储执行依赖覆盖后续消费者；本调用不提交或等待。
    /// 原存储及最后消费者的寿命／访问约束继续成立，外部别名不得绕过原写入撤回。
    pub unsafe fn produced_element(&mut self, range: ElementRange) {
        produced_element(&mut self.domains, range);
    }
}

#[repr(C)]
struct DomainRemapSpan {
    data: DomainAddress,
    count: usize,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct DomainRemapGroups {
    data: DomainAddress,
    count: usize,
    group: unsafe extern "C" fn(DomainAddress, usize) -> DomainRemapSpan,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct DomainDestination {
    part: usize,
    slot: usize,
}

#[repr(C)]
struct DomainRoutingRelation {
    domain: usize,
    count_binding: usize,
    prefix: u32,
}

impl From<&DomainRelation> for DomainRoutingRelation {
    fn from(relation: &DomainRelation) -> Self {
        match relation {
            DomainRelation::Prefix { domain, count, .. } => Self {
                domain: *domain, count_binding: count.binding, prefix: 1,
            },
            DomainRelation::Element(range) => Self { domain: range.binding, count_binding: 0, prefix: 0 },
        }
    }
}

#[repr(C)]
struct TaskRelationTarget {
    binding: usize,
    present: u32,
}

#[repr(C)]
struct TaskRelationEdit {
    index: usize,
    domain: usize,
    count_binding: usize,
    complete: u32,
}

#[repr(C)]
struct TaskRelationHost {
    context: *mut std::ffi::c_void,
    relation: unsafe extern "C" fn(DomainAddress, usize) -> DomainRoutingRelation,
    lookup: unsafe extern "C" fn(DomainAddress, usize) -> TaskRelationTarget,
    emit: unsafe extern "C" fn(*mut std::ffi::c_void, TaskRelationEdit) -> u32,
}

unsafe extern "C" {
    #[link_name = "codec.type_layout::route_task_relations"]
    fn route_task_relations(count: usize, transfer: u32, host: TaskRelationHost) -> usize;
}

struct TaskRelationInput<'a, Lookup, Emit> {
    source: &'a DomainRelations,
    lookup: Lookup,
    emit: Emit,
}

unsafe extern "C" fn task_relation<Lookup, Emit>(address: DomainAddress, index: usize) -> DomainRoutingRelation {
    let input = unsafe { &*address.cast::<TaskRelationInput<'_, Lookup, Emit>>() };
    (&input.source[index]).into()
}

unsafe extern "C" fn task_lookup<Lookup: Fn(usize) -> Option<usize>, Emit>(
    address: DomainAddress, index: usize,
) -> TaskRelationTarget {
    let input = unsafe { &*address.cast::<TaskRelationInput<'_, Lookup, Emit>>() };
    match (input.lookup)(index) {
        Some(binding) => TaskRelationTarget { binding, present: 1 },
        None => TaskRelationTarget { binding: 0, present: 0 },
    }
}

unsafe extern "C" fn task_emit<Lookup, Emit: FnMut(TaskRelationEdit) -> bool>(
    address: *mut std::ffi::c_void, edit: TaskRelationEdit,
) -> u32 {
    let input = unsafe { &mut *address.cast::<TaskRelationInput<'_, Lookup, Emit>>() };
    u32::from((input.emit)(edit))
}

pub(crate) struct TaskRelationPlan {
    edits: Vec<TaskRelationEdit>,
    pub(crate) moved: usize,
}

impl DomainRelations {
    fn route_task<Lookup, Emit>(&self, transfer: bool, lookup: Lookup, emit: Emit) -> usize
    where
        Lookup: Fn(usize) -> Option<usize>,
        Emit: FnMut(TaskRelationEdit) -> bool,
    {
        let mut input = TaskRelationInput { source: self, lookup, emit };
        let host = TaskRelationHost { context: std::ptr::from_mut(&mut input).cast(),
            relation: task_relation::<Lookup, Emit>, lookup: task_lookup::<Lookup, Emit>,
            emit: task_emit::<Lookup, Emit> };
        unsafe { route_task_relations(self.len(), u32::from(transfer), host) }
    }

    pub(crate) fn borrow_task_into(&self, destination: &mut Self, selected: impl Fn(usize) -> bool) {
        self.route_task(false, |index| selected(index).then_some(index), |edit| {
            destination.push(self[edit.index].clone());
            true
        });
    }

    pub(crate) fn plan_task_transfer(&self, lookup: impl Fn(usize) -> Option<usize>) -> Result<TaskRelationPlan> {
        let mut edits = Vec::new();
        let mut error = None;
        let moved = self.route_task(true, lookup, |edit| {
            if let Err(failure) = edits.try_reserve(1) {
                error = Some(failure);
                return false;
            }
            edits.push(edit);
            true
        });
        if let Some(error) = error { return Err(error.into()); }
        Ok(TaskRelationPlan { edits, moved })
    }

    pub(crate) fn transfer_task_into(&mut self, destination: &mut Self, plan: TaskRelationPlan) {
        if plan.edits.is_empty() { return; }
        let mut pending = plan.edits.iter().peekable();
        let mut index = 0;
        let rows = self.deref_mut().extract_if(.., |_| {
            let extract = pending.peek().is_some_and(|edit| edit.index == index);
            if extract { pending.next(); }
            index += 1;
            extract
        });
        destination.extend(rows.zip(&plan.edits).filter_map(|(mut relation, edit)| {
            if edit.complete == 0 { return None; }
            match &mut relation {
                DomainRelation::Prefix { domain, count, .. } => {
                    *domain = edit.domain;
                    count.binding = edit.count_binding;
                }
                DomainRelation::Element(range) => range.binding = edit.domain,
            }
            Some(relation)
        }));
    }
}

struct DomainRoutingInput<'a, D> {
    relations: &'a mut [DomainRelation],
    positions: &'a [Vec<DomainDestination>],
    parts: &'a mut [DomainBindings<D>],
}

struct DomainTransfer<'a, D> {
    slots: Vec<Option<D>>,
    parts: &'a mut [DomainBindings<D>],
}

type DomainTransferCallback = unsafe extern "C" fn(*mut std::ffi::c_void, usize, usize, u32) -> u32;

#[repr(C)]
struct DomainRoutingHost {
    context: *mut std::ffi::c_void,
    relation: unsafe extern "C" fn(DomainAddress, usize) -> DomainRoutingRelation,
    destinations: unsafe extern "C" fn(DomainAddress, usize) -> DomainRemapSpan,
    prefix: unsafe extern "C" fn(*mut std::ffi::c_void, usize, DomainDestination, DomainDestination),
    element: unsafe extern "C" fn(*mut std::ffi::c_void, usize, DomainDestination, u32),
}

unsafe extern "C" {
    #[link_name = "codec.type_layout::count_domain_destinations"]
    fn count_domain_destinations(groups: DomainRemapGroups, counts: DomainRemapSpan) -> bool;
    #[link_name = "codec.type_layout::transfer_domain_destinations"]
    fn transfer_domain_destinations(groups: DomainRemapGroups, counts: *mut usize,
        output: *mut std::ffi::c_void, deliver: DomainTransferCallback) -> bool;
    #[link_name = "codec.type_layout::route_domain_relations"]
    fn route_domain_relations(count: usize, host: DomainRoutingHost);
}

unsafe extern "C" fn remap_group(address: DomainAddress, part: usize) -> DomainRemapSpan {
    let group = unsafe { *address.cast::<&[usize]>().add(part) };
    DomainRemapSpan { data: group.as_ptr().cast(), count: group.len() }
}

unsafe extern "C" fn remap_relation<D>(address: DomainAddress, index: usize) -> DomainRoutingRelation {
    let routing = unsafe { &*address.cast::<DomainRoutingInput<'_, D>>() };
    (&routing.relations[index]).into()
}

unsafe extern "C" fn remap_destinations<D>(address: DomainAddress, source: usize) -> DomainRemapSpan {
    let routing = unsafe { &*address.cast::<DomainRoutingInput<'_, D>>() };
    let values = &routing.positions[source];
    DomainRemapSpan { data: values.as_ptr().cast(), count: values.len() }
}

unsafe extern "C" fn remap_prefix<D>(
    address: *mut std::ffi::c_void, index: usize, domain: DomainDestination, count: DomainDestination,
) {
    let routing = unsafe { &mut *address.cast::<DomainRoutingInput<'_, D>>() };
    let DomainRelation::Prefix { offset, bytes, count: original, .. } = &routing.relations[index] else { unreachable!() };
    routing.parts[domain.part].domains.push(DomainRelation::Prefix {
        domain: domain.slot, offset: *offset, bytes: *bytes,
        count: PrefixCount { binding: count.slot, word: original.word },
    });
}

unsafe extern "C" fn remap_element<D>(
    address: *mut std::ffi::c_void, index: usize, destination: DomainDestination, last: u32,
) {
    let routing = unsafe { &mut *address.cast::<DomainRoutingInput<'_, D>>() };
    let DomainRelation::Element(range) = &mut routing.relations[index] else { unreachable!() };
    let intervals = if last == 0 { range.intervals.clone() } else { std::mem::take(&mut range.intervals) };
    routing.parts[destination.part].domains.push(DomainRelation::Element(ElementRange {
        binding: destination.slot, offset: range.offset, scalar: range.scalar, intervals, known_bits: range.known_bits,
    }));
}

unsafe extern "C" fn deliver_domain_storage<D: DomainStorage>(
    address: *mut std::ffi::c_void, source: usize, part: usize, last: u32,
) -> u32 {
    let transfer = unsafe { &mut *address.cast::<DomainTransfer<'_, D>>() };
    let value = if last != 0 { transfer.slots[source].take() }
        else { transfer.slots[source].as_ref().unwrap().read_binding() };
    let Some(value) = value else { return 0 };
    transfer.parts[part].datasets.push(value);
    1
}

struct FrameInputProjection<'a, 'b, D> {
    domains: &'a [DomainRelation],
    targets: &'a RelationTargets<'b, D, FrameInputField>,
    slots: StorageSlots<'b>,
    seen: Vec<u64>,
    counts: Vec<u64>,
    result: DomainRelations,
}

#[repr(C)]
struct FrameInputRange {
    fact: DomainRangeFact,
    width: u32,
}

#[repr(C)]
struct FrameInputHost {
    context: *mut std::ffi::c_void,
    source: unsafe extern "C" fn(DomainAddress, usize) -> usize,
    fields: unsafe extern "C" fn(DomainAddress, usize) -> DomainRemapSpan,
    prefix: unsafe extern "C" fn(DomainAddress, usize) -> DomainPrefix,
    range: unsafe extern "C" fn(DomainAddress, usize) -> FrameInputRange,
    interval: unsafe extern "C" fn(DomainAddress, usize) -> DomainInterval,
    allocate: unsafe extern "C" fn(*mut std::ffi::c_void, usize, u32) -> *mut u64,
    add_prefix: unsafe extern "C" fn(*mut std::ffi::c_void, DomainPrefix),
    add_range: unsafe extern "C" fn(*mut std::ffi::c_void, usize, DomainOutputLocation),
}

unsafe extern "C" {
    #[link_name = "codec.type_layout::project_frame_input_facts"]
    fn project_frame_input_facts(count: usize, writes: StageWriteHost, host: FrameInputHost);
}

unsafe extern "C" fn projection_source<D: DomainStorage>(address: DomainAddress, original: usize) -> usize {
    let input = unsafe { &*address.cast::<FrameInputProjection<'_, '_, D>>() };
    input.slots.selected(original).and_then(|slot| input.targets.source(slot)).unwrap_or(usize::MAX)
}

unsafe extern "C" fn projection_fields<D>(address: DomainAddress, source: usize) -> DomainRemapSpan {
    let input = unsafe { &*address.cast::<FrameInputProjection<'_, '_, D>>() };
    let fields = &input.targets.positions[source];
    DomainRemapSpan { data: fields.as_ptr().cast(), count: fields.len() }
}

unsafe extern "C" fn projection_prefix<D>(address: DomainAddress, index: usize) -> DomainPrefix {
    let input = unsafe { &*address.cast::<FrameInputProjection<'_, '_, D>>() };
    prefix_fact(&input.domains[index])
}

unsafe extern "C" fn projection_range<D>(address: DomainAddress, index: usize) -> FrameInputRange {
    let input = unsafe { &*address.cast::<FrameInputProjection<'_, '_, D>>() };
    let DomainRelation::Element(range) = &input.domains[index] else { unreachable!() };
    FrameInputRange { fact: range.into(), width: range.scalar.size() }
}

unsafe extern "C" fn allocate_projection<D>(address: *mut std::ffi::c_void, count: usize, columns: u32) -> *mut u64 {
    let input = unsafe { &mut *address.cast::<FrameInputProjection<'_, '_, D>>() };
    let storage = if columns == 0 { &mut input.seen } else { &mut input.counts };
    storage.resize(count, 0);
    storage.as_mut_ptr()
}

unsafe extern "C" fn add_projection_prefix<D>(address: *mut std::ffi::c_void, prefix: DomainPrefix) {
    let input = unsafe { &mut *address.cast::<FrameInputProjection<'_, '_, D>>() };
    input.result.push(prefix.into());
}

unsafe extern "C" fn add_projection_range<D>(
    address: *mut std::ffi::c_void, index: usize, location: DomainOutputLocation,
) {
    let input = unsafe { &mut *address.cast::<FrameInputProjection<'_, '_, D>>() };
    let DomainRelation::Element(range) = &input.domains[index] else { unreachable!() };
    input.result.push(DomainRelation::Element(ElementRange {
        binding: location.binding, offset: location.offset, ..range.clone()
    }));
}

/// Project initial private-frame facts that survive the first stage's writes.
pub(crate) fn initial_frame_relations<D: DomainStorage>(
    datasets: &[D],
    domains: &[DomainRelation],
    program: &ExecutionPlan,
    slots: StorageSlots<'_>,
) -> Vec<DomainRelation> {
    if domains.is_empty() {
        return Vec::new();
    }
    let Some(first_stage) = program.stages().first() else { return Vec::new(); };
    let fields = program.buffers().iter().enumerate().map(|(binding, buffer)| {
        let (source, start) = slots.location(binding);
        (source, FrameInputField { binding, start, bytes: buffer.ty.size })
    });
    let targets = RelationTargets::new(datasets, program.buffers().len(), fields);
    let mut input = FrameInputProjection {
        domains, targets: &targets, slots, seen: Vec::new(), counts: Vec::new(), result: DomainRelations::default(),
    };
    let host = FrameInputHost {
        context: std::ptr::from_mut(&mut input).cast(), source: projection_source::<D>,
        fields: projection_fields::<D>, prefix: projection_prefix::<D>, range: projection_range::<D>,
        interval: domain_interval, allocate: allocate_projection::<D>, add_prefix: add_projection_prefix::<D>,
        add_range: add_projection_range::<D>,
    };
    unsafe { project_frame_input_facts(domains.len(), stage_write_host(&first_stage.write_regions), host); }
    input.result.sort();
    input.result.into_vec()
}

pub(crate) fn produce(
    domains: &mut DomainRelations,
    program: &dyn ProgramInterface,
    binding: impl Fn(usize) -> (usize, u32),
    count: impl Fn(usize) -> u32,
) {
    let prefixes = program.prefix_guarantees();
    let elements = program.element_guarantees();
    publish(domains, prefixes, elements, |index| program.buffers()[index].ty.size, binding, count);
    domains.sort_unique();
}

pub(crate) fn publish<S, B, C>(
    domains: &mut DomainRelations,
    prefixes: &[PrefixRelation],
    elements: &[ElementFact],
    size: S,
    binding: B,
    count: C,
)
where
    S: Fn(usize) -> u32,
    B: Fn(usize) -> (usize, u32),
    C: Fn(usize) -> u32,
{
    if prefixes.is_empty() && elements.is_empty() {
        return;
    }
    let mut input = DomainPublicationInput { domains, prefixes, elements, size, binding, count };
    let host = DomainPublicationHost {
        context: std::ptr::from_mut(&mut input).cast(),
        prefix: output_prefix::<S, B, C>,
        element: output_element::<S, B, C>,
        location: output_location::<S, B, C>,
        count: output_count::<S, B, C>,
        known_count: output_known_count::<S, B, C>,
        known: output_known::<S, B, C>,
        add_prefix: append_prefix::<S, B, C>,
        put_element: put_element::<S, B, C>,
    };
    unsafe { publish_domain_facts(prefixes.len(), elements.len(), host); }
}

struct DomainPublicationInput<'a, S, B, C> {
    domains: &'a mut Vec<DomainRelation>,
    prefixes: &'a [PrefixRelation],
    elements: &'a [ElementFact],
    size: S,
    binding: B,
    count: C,
}

#[repr(C)]
struct DomainOutputLocation {
    binding: usize,
    offset: u32,
}

#[repr(C)]
#[derive(Default)]
struct DomainOutputKey {
    binding: usize,
    offset: u32,
    scalar: u32,
    present: u32,
}

#[repr(C)]
struct DomainElementPublication {
    source: usize,
    merge_at: usize,
    binding: usize,
    upper: u64,
    offset: u32,
    interval: u32,
}

type KnownDomainOutput = unsafe extern "C" fn(DomainAddress, usize) -> DomainOutputKey;

#[repr(C)]
struct DomainPublicationHost {
    context: *mut std::ffi::c_void,
    prefix: unsafe extern "C" fn(DomainAddress, usize) -> DomainPrefix,
    element: unsafe extern "C" fn(DomainAddress, usize) -> DomainElementRequirement,
    location: unsafe extern "C" fn(DomainAddress, usize) -> DomainOutputLocation,
    count: unsafe extern "C" fn(DomainAddress, usize) -> u32,
    known_count: unsafe extern "C" fn(DomainAddress) -> usize,
    known: KnownDomainOutput,
    add_prefix: unsafe extern "C" fn(*mut std::ffi::c_void, DomainPrefix),
    put_element: unsafe extern "C" fn(*mut std::ffi::c_void, DomainElementPublication),
}

#[repr(C)]
struct DomainCompletionRanges {
    intervals: *const blanguage::resource::ElementInterval,
    count: usize,
    limits: *const u32,
    limit_count: usize,
}

unsafe extern "C" {
    #[link_name = "codec.type_layout::publish_domain_facts"]
    fn publish_domain_facts(prefixes: usize, elements: usize, host: DomainPublicationHost);
    #[link_name = "codec.type_layout::find_domain_output"]
    fn find_domain_output(key: DomainOutputKey, count: usize, context: DomainAddress, known: KnownDomainOutput) -> usize;
    #[link_name = "codec.type_layout::bound_domain_completion"]
    fn bound_domain_completion(input: DomainCompletionRanges, output: *mut std::ffi::c_void,
        push: unsafe extern "C" fn(*mut std::ffi::c_void, DomainInterval));
}

unsafe extern "C" fn output_prefix<S, B, C>(address: DomainAddress, index: usize) -> DomainPrefix
where S: Fn(usize) -> u32 {
    let input = unsafe { &*address.cast::<DomainPublicationInput<'_, S, B, C>>() };
    prefix_view(&input.prefixes[index], &input.size)
}

unsafe extern "C" fn output_element<S, B, C>(address: DomainAddress, index: usize) -> DomainElementRequirement {
    let input = unsafe { &*address.cast::<DomainPublicationInput<'_, S, B, C>>() };
    element_view(&input.elements[index])
}

unsafe extern "C" fn output_location<S, B, C>(address: DomainAddress, index: usize) -> DomainOutputLocation
where B: Fn(usize) -> (usize, u32) {
    let input = unsafe { &*address.cast::<DomainPublicationInput<'_, S, B, C>>() };
    let (binding, offset) = (input.binding)(index);
    DomainOutputLocation { binding, offset }
}

unsafe extern "C" fn output_count<S, B, C>(address: DomainAddress, index: usize) -> u32
where C: Fn(usize) -> u32 {
    let input = unsafe { &*address.cast::<DomainPublicationInput<'_, S, B, C>>() };
    (input.count)(index)
}

unsafe extern "C" fn output_known_count<S, B, C>(address: DomainAddress) -> usize {
    let input = unsafe { &*address.cast::<DomainPublicationInput<'_, S, B, C>>() };
    input.domains.len()
}

fn output_key(relation: &DomainRelation) -> DomainOutputKey {
    match relation {
        DomainRelation::Element(range) => DomainOutputKey {
            binding: range.binding, offset: range.offset, scalar: range.scalar as u32, present: 1,
        },
        DomainRelation::Prefix { .. } => DomainOutputKey::default(),
    }
}

unsafe extern "C" fn output_known<S, B, C>(address: DomainAddress, index: usize) -> DomainOutputKey {
    let input = unsafe { &*address.cast::<DomainPublicationInput<'_, S, B, C>>() };
    output_key(&input.domains[index])
}

unsafe extern "C" fn append_prefix<S, B, C>(address: *mut std::ffi::c_void, prefix: DomainPrefix) {
    let input = unsafe { &mut *address.cast::<DomainPublicationInput<'_, S, B, C>>() };
    input.domains.push(prefix.into());
}

fn place_domain_range(
    domains: &mut Vec<DomainRelation>, at: usize, range: Cow<'_, ElementRange>, binding: usize, offset: u32,
) {
    if at == domains.len() {
        domains.push(DomainRelation::Element(ElementRange { binding, offset, ..range.into_owned() }));
    } else {
        let DomainRelation::Element(known) = &mut domains[at] else { unreachable!() };
        known.intersect(&range);
    }
}

unsafe extern "C" fn put_element<S, B, C>(address: *mut std::ffi::c_void, output: DomainElementPublication) {
    let input = unsafe { &mut *address.cast::<DomainPublicationInput<'_, S, B, C>>() };
    let range = match &input.elements[output.source] {
        ElementFact::Range(range) => Cow::Borrowed(range),
        ElementFact::Index { .. } => Cow::Owned(ElementRange {
            binding: output.binding, offset: output.offset, scalar: Scalar::U32, known_bits: (0, 0),
            intervals: (output.interval != 0).then_some((0, output.upper)).into_iter().collect(),
        }),
    };
    place_domain_range(input.domains, output.merge_at, range, output.binding, output.offset);
}

unsafe extern "C" fn known_output(address: DomainAddress, index: usize) -> DomainOutputKey {
    let domains = unsafe { &*address.cast::<Vec<DomainRelation>>() };
    output_key(&domains[index])
}

fn produced_element(domains: &mut Vec<DomainRelation>, range: ElementRange) {
    let ElementRange { binding, offset, scalar, .. } = range;
    let key = DomainOutputKey { binding, offset, scalar: scalar as u32, present: 1 };
    let selected = unsafe { find_domain_output(key, domains.len(), std::ptr::from_ref(domains).cast(), known_output) };
    place_domain_range(domains, selected, Cow::Owned(range), binding, offset);
}

pub(crate) fn completion_intervals(intervals: &[blanguage::resource::ElementInterval], limits: &[u32]) -> Vec<(u64, u64)> {
    let mut output = Vec::<(u64, u64)>::new();
    let input = DomainCompletionRanges {
        intervals: intervals.as_ptr(), count: intervals.len(), limits: limits.as_ptr(), limit_count: limits.len(),
    };
    unsafe { bound_domain_completion(input, std::ptr::from_mut(&mut output).cast(), push_completion_interval); }
    output
}

unsafe extern "C" fn push_completion_interval(address: *mut std::ffi::c_void, interval: DomainInterval) {
    let output = unsafe { &mut *address.cast::<Vec<(u64, u64)>>() };
    output.push((interval.lower, interval.upper));
}

type DomainAddress = *const std::ffi::c_void;

struct DomainRequirementInput<'a, F> {
    dataset: F,
    relation: &'a [DomainRelation],
    program: &'a dyn ProgramInterface,
    slots: StorageSlots<'a>,
}

#[repr(C)]
struct DomainSlot {
    slot: usize,
    original: usize,
    offset: u32,
}

#[repr(C)]
#[derive(Default)]
struct DomainIdentity {
    key: usize,
    present: u32,
}

#[repr(C)]
#[derive(Default)]
struct DomainPrefix {
    domain: usize,
    count_binding: usize,
    start: u32,
    bytes: u32,
    word: u32,
    present: u32,
}

impl From<DomainPrefix> for DomainRelation {
    fn from(prefix: DomainPrefix) -> Self {
        Self::Prefix {
            domain: prefix.domain, offset: prefix.start, bytes: prefix.bytes,
            count: PrefixCount { binding: prefix.count_binding, word: prefix.word },
        }
    }
}

#[repr(C)]
#[derive(Default)]
struct DomainRangeFact {
    binding: usize,
    intervals: DomainAddress,
    count: usize,
    mask: u64,
    value: u64,
    order_bias: u64,
    offset: u32,
    scalar: u32,
    present: u32,
}

impl From<&ElementRange> for DomainRangeFact {
    fn from(range: &ElementRange) -> Self {
        Self {
            binding: range.binding,
            intervals: range.intervals.as_ptr().cast(),
            count: range.intervals.len(),
            mask: range.known_bits.0,
            value: range.known_bits.1,
            order_bias: range.scalar.order_bias(),
            offset: range.offset,
            scalar: range.scalar as u32,
            present: 1,
        }
    }
}

#[repr(C)]
struct DomainElementRequirement {
    fact: DomainRangeFact,
    target: usize,
    index: u32,
}

#[repr(C)]
struct DomainInterval {
    lower: u64,
    upper: u64,
}

#[repr(C)]
struct DomainAdmissionHost {
    context: DomainAddress,
    slot: unsafe extern "C" fn(DomainAddress, usize) -> DomainSlot,
    identity: unsafe extern "C" fn(DomainAddress, usize, u32) -> DomainIdentity,
    elements: unsafe extern "C" fn(DomainAddress, usize) -> u32,
    prefix: unsafe extern "C" fn(DomainAddress, usize) -> DomainPrefix,
    known_prefix: unsafe extern "C" fn(DomainAddress, usize) -> DomainPrefix,
    element: unsafe extern "C" fn(DomainAddress, usize) -> DomainElementRequirement,
    known_element: unsafe extern "C" fn(DomainAddress, usize) -> DomainRangeFact,
    interval: unsafe extern "C" fn(DomainAddress, usize) -> DomainInterval,
}

#[repr(C)]
struct DomainAdmission {
    index: usize,
    status: u32,
}

unsafe extern "C" {
    #[link_name = "codec.type_layout::require_domain_facts"]
    fn require_domain_facts(prefixes: usize, elements: usize, known: usize, host: DomainAdmissionHost) -> DomainAdmission;
}

unsafe extern "C" fn domain_slot<F>(address: DomainAddress, logical: usize) -> DomainSlot {
    let input = unsafe { &*address.cast::<DomainRequirementInput<'_, F>>() };
    let (slot, offset) = input.slots.location(logical);
    let (original, _) = input.slots.original(logical);
    DomainSlot { slot, original, offset }
}

unsafe extern "C" fn domain_identity<'a, D, F>(address: DomainAddress, binding: usize, original: u32) -> DomainIdentity
where
    D: DomainStorage + 'a,
    F: Fn(usize) -> Option<&'a D>,
{
    let input = unsafe { &*address.cast::<DomainRequirementInput<'_, F>>() };
    let slot = if original != 0 { input.slots.selected(binding) } else { Some(binding) };
    slot.and_then(&input.dataset).and_then(D::read_identity)
        .map_or_else(DomainIdentity::default, |key| DomainIdentity { key, present: 1 })
}

unsafe extern "C" fn domain_elements<'a, D, F>(address: DomainAddress, slot: usize) -> u32
where
    D: DomainStorage + 'a,
    F: Fn(usize) -> Option<&'a D>,
{
    let input = unsafe { &*address.cast::<DomainRequirementInput<'_, F>>() };
    (input.dataset)(slot).unwrap().element_count()
}

fn prefix_view(relation: &PrefixRelation, size: impl FnOnce(usize) -> u32) -> DomainPrefix {
    let (start, bytes) = relation.domain_region.unwrap_or_else(|| (0, size(relation.domain)));
    DomainPrefix { domain: relation.domain, count_binding: relation.count.binding, start, bytes, word: relation.count.word, present: 1 }
}

unsafe extern "C" fn domain_prefix<F>(address: DomainAddress, index: usize) -> DomainPrefix {
    let input = unsafe { &*address.cast::<DomainRequirementInput<'_, F>>() };
    prefix_view(&input.program.prefix_requirements()[index], |i| input.program.buffers()[i].ty.size)
}

fn prefix_fact(fact: &DomainRelation) -> DomainPrefix {
    match fact {
        DomainRelation::Prefix { domain, offset, bytes, count } => DomainPrefix {
            domain: *domain, count_binding: count.binding, start: *offset, bytes: *bytes, word: count.word, present: 1,
        },
        DomainRelation::Element(_) => DomainPrefix::default(),
    }
}

unsafe extern "C" fn known_domain_prefix<F>(address: DomainAddress, index: usize) -> DomainPrefix {
    let input = unsafe { &*address.cast::<DomainRequirementInput<'_, F>>() };
    prefix_fact(&input.relation[index])
}

fn element_view(fact: &ElementFact) -> DomainElementRequirement {
    match fact {
        ElementFact::Range(range) => DomainElementRequirement { fact: range.into(), target: 0, index: 0 },
        ElementFact::Index { binding, offset, target } => DomainElementRequirement {
            fact: DomainRangeFact { binding: *binding, offset: *offset, scalar: Scalar::U32 as u32, ..DomainRangeFact::default() },
            target: *target, index: 1,
        },
    }
}

unsafe extern "C" fn domain_element<F>(address: DomainAddress, index: usize) -> DomainElementRequirement {
    let input = unsafe { &*address.cast::<DomainRequirementInput<'_, F>>() };
    element_view(&input.program.element_requirements()[index])
}

fn range_fact(fact: &DomainRelation) -> DomainRangeFact {
    match fact {
        DomainRelation::Element(range) => range.into(),
        DomainRelation::Prefix { .. } => DomainRangeFact::default(),
    }
}

unsafe extern "C" fn known_domain_element<F>(address: DomainAddress, index: usize) -> DomainRangeFact {
    let input = unsafe { &*address.cast::<DomainRequirementInput<'_, F>>() };
    range_fact(&input.relation[index])
}

unsafe extern "C" fn domain_interval(intervals: DomainAddress, index: usize) -> DomainInterval {
    let (lower, upper) = unsafe { *intervals.cast::<(u64, u64)>().add(index) };
    DomainInterval { lower, upper }
}

pub(crate) fn require<'a, D, F>(
    dataset: F,
    domains: &[DomainRelation],
    program: &dyn ProgramInterface,
    slots: StorageSlots<'_>,
) -> Result<()>
where
    D: DomainStorage + 'a,
    F: Fn(usize) -> Option<&'a D>,
{
    let prefixes = program.prefix_requirements();
    let elements = program.element_requirements();
    if prefixes.is_empty() && elements.is_empty() {
        return Ok(());
    }
    let input = DomainRequirementInput { dataset, relation: domains, program, slots };
    let host = DomainAdmissionHost {
        context: std::ptr::from_ref(&input).cast(),
        slot: domain_slot::<F>,
        identity: domain_identity::<D, F>,
        elements: domain_elements::<D, F>,
        prefix: domain_prefix::<F>,
        known_prefix: known_domain_prefix::<F>,
        element: domain_element::<F>,
        known_element: known_domain_element::<F>,
        interval: domain_interval,
    };
    let result = unsafe { require_domain_facts(prefixes.len(), elements.len(), domains.len(), host) };
    match result.status {
        0 => Ok(()),
        1 => {
            let relation = &prefixes[result.index];
            Err(error(format!("程序 {} 缺少绑定 {} 与 {} 的有效域所有权", program.name(),
                program.buffers()[relation.domain].name, program.buffers()[relation.count.binding].name)))
        }
        _ => {
            let (logical, word) = match &elements[result.index] {
                ElementFact::Range(range) => (range.binding, range.offset),
                ElementFact::Index { binding, offset, .. } => (*binding, *offset),
            };
            Err(error(format!("程序 {} 缺少绑定 {} 字段 {} 的已生产数值范围",
                program.name(), program.buffers()[logical].name, word)))
        }
    }
}

type VisitStageWrite = unsafe extern "C" fn(*mut std::ffi::c_void, u32, u32) -> u32;

#[repr(C)]
#[derive(Clone, Copy)]
pub(crate) struct StageWriteHost {
    context: *const std::ffi::c_void,
    visit: unsafe extern "C" fn(*const std::ffi::c_void, usize, *mut std::ffi::c_void, VisitStageWrite),
}

unsafe extern "C" {
    #[link_name = "codec.type_layout::stage_write_overlaps"]
    fn stage_write_overlaps(argument: usize, binding_offset: u32, start: u32, width: u32, host: StageWriteHost) -> bool;
}

fn stage_write_host(write_regions: &BTreeMap<usize, BTreeSet<(u32, u32)>>) -> StageWriteHost {
    StageWriteHost { context: std::ptr::from_ref(write_regions).cast(), visit: visit_stage_writes }
}

unsafe extern "C" fn visit_stage_writes(
    context: *const std::ffi::c_void, binding: usize, state: *mut std::ffi::c_void, visit: VisitStageWrite,
) {
    let write_regions = unsafe { &*context.cast::<BTreeMap<usize, BTreeSet<(u32, u32)>>>() };
    if let Some(regions) = write_regions.get(&binding) {
        for &(from, to) in regions {
            if unsafe { visit(state, from, to) } == 0 { break; }
        }
    }
}

pub(crate) fn invalidate(
    domains: &mut DomainRelations,
    write_regions: &BTreeMap<usize, BTreeSet<(u32, u32)>>,
    slots: StorageSlots<'_>,
) {
    if write_regions.is_empty() {
        return;
    }
    let writes = stage_write_host(write_regions);
    domains.retain(|relation| {
        let (owner, start, width) = relation.write_dependency();
        !match slots {
            StorageSlots::Direct => unsafe { stage_write_overlaps(owner, 0, start, width, writes) },
            StorageSlots::Frame(arguments) => arguments.overlaps_stage_write(owner, start, width, writes),
        }
    });
}
