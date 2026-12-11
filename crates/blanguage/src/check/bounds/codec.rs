//! Physical storage and wire representation of compiled B conditions.
use super::tree::Facts;
use crate::codec::{
    ReadStatus,
    contracts::{self, Address, Bytes, Native, Slot, address, append, slot},
};
use std::{ffi::c_void, mem::{ManuallyDrop, MaybeUninit}, ptr::{self, NonNull}};

mod slots {
    use super::{Condition, SharedCondition};
    use std::{ffi::c_void, ops::Deref, slice};

    /// The B buffer owns the strong reference in each present slot.
    #[repr(C)]
    pub(crate) struct ConditionSlots {
        records: *mut Option<SharedCondition>,
        root: usize,
        count: usize,
        capacity: usize,
    }

    unsafe impl Send for ConditionSlots {}
    unsafe impl Sync for ConditionSlots {}

    unsafe extern "C" {
        #[link_name = "bootstrap.clause_storage::condition_slots_push"]
        fn push(owner: &mut ConditionSlots, payload: *mut c_void);
        #[link_name = "bootstrap.clause_storage::condition_slots_resize"]
        fn resize(owner: &mut ConditionSlots, width: usize);
        #[link_name = "bootstrap.clause_storage::condition_slots_clear"]
        fn clear(owner: &mut ConditionSlots);
        #[link_name = "bootstrap.clause_storage::condition_slots_copy"]
        fn copy(original: &ConditionSlots, output: &mut ConditionSlots);
        #[link_name = "bootstrap.clause_storage::condition_slots_set"]
        fn set(owner: &mut ConditionSlots, index: usize, payload: *mut c_void);
        #[link_name = "bootstrap.condition_slot_fields::condition_slots_conjoin"]
        fn conjoin(owner: &mut ConditionSlots, index: usize, no: *mut c_void, yes: *mut c_void);
        #[link_name = "bootstrap.condition_slot_fields::condition_slots_rows"]
        fn rows(owner: &ConditionSlots, count: &mut usize) -> *const Option<SharedCondition>;
        #[link_name = "bootstrap.condition_order::equal_condition_slots"]
        fn equal(left: &ConditionSlots, right: &ConditionSlots) -> bool;
    }

    impl ConditionSlots {
        pub(crate) const fn new() -> Self {
            Self { records: std::ptr::null_mut(), root: 0, count: 0, capacity: 0 }
        }

        pub(crate) fn resize(&mut self, width: usize) {
            unsafe { resize(self, width) }
        }

        pub(crate) fn push(&mut self, condition: Option<SharedCondition>) {
            let payload = condition.map_or(std::ptr::null_mut(), SharedCondition::into_raw);
            unsafe { push(self, payload) }
        }

        pub(crate) fn set(&mut self, index: usize, condition: Option<SharedCondition>) {
            assert!(index < self.count);
            let payload = condition.map_or(std::ptr::null_mut(), SharedCondition::into_raw);
            unsafe { set(self, index, payload) }
        }

        pub(crate) fn merge(&mut self, index: usize, condition: &Condition) {
            assert!(index < self.count);
            unsafe { conjoin(self, index, condition.cases[0].raw(), condition.cases[1].raw()) }
        }
    }

    impl Default for ConditionSlots {
        fn default() -> Self { Self::new() }
    }

    impl Drop for ConditionSlots {
        fn drop(&mut self) { unsafe { clear(self) }; }
    }

    impl Clone for ConditionSlots {
        fn clone(&self) -> Self {
            let mut copy_slots = Self::new();
            unsafe { copy(self, &mut copy_slots) };
            copy_slots
        }
    }

    impl Deref for ConditionSlots {
        type Target = [Option<SharedCondition>];

        fn deref(&self) -> &Self::Target {
            let mut count = 0;
            let records = unsafe { rows(self, &mut count) };
            if count == 0 { return &[]; }
            // Option<SharedCondition> uses the nullable native payload pointer.
            unsafe { slice::from_raw_parts(records, count) }
        }
    }

    impl PartialEq for ConditionSlots {
        fn eq(&self, other: &Self) -> bool {
            unsafe { equal(self, other) }
        }
    }
    impl Eq for ConditionSlots {}

    impl Extend<Option<SharedCondition>> for ConditionSlots {
        fn extend<I: IntoIterator<Item = Option<SharedCondition>>>(&mut self, source: I) {
            for condition in source { self.push(condition); }
        }
    }
    impl FromIterator<Option<SharedCondition>> for ConditionSlots {
        fn from_iter<I: IntoIterator<Item = Option<SharedCondition>>>(source: I) -> Self {
            let mut result = Self::new();
            result.extend(source);
            result
        }
    }
    impl<const N: usize> From<[Option<SharedCondition>; N]> for ConditionSlots {
        fn from(source: [Option<SharedCondition>; N]) -> Self { source.into_iter().collect() }
    }


}
pub(crate) use slots::ConditionSlots;

type Borrowed = *const c_void;
type Append = unsafe extern "C" fn(Slot, *const u8, usize);

#[repr(C)]
#[derive(Default)]
struct GraphTree {
    records: *mut c_void,
    root: usize,
    count: usize,
    capacity: usize,
}

#[repr(C)]
#[derive(Default)]
struct GraphIdentities {
    entries: *mut c_void,
    count: usize,
    capacity: usize,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub(crate) struct ConditionNodes {
    pub(crate) fields: *const c_void,
    pub(crate) count: usize,
}

#[repr(C)]
#[derive(Default)]
pub(crate) struct CanonicalGraph<'a> {
    nodes: GraphTree,
    identities: GraphIdentities,
    roots: std::marker::PhantomData<&'a Clause>,
}

#[repr(C)]
struct ConditionRead {
    wire: ReadStatus,
    invalid_reference: u32,
}

#[repr(C)]
struct ConditionOrderRoots<'a> {
    when_false: Option<&'a Clause>,
    when_true: &'a Clause,
}

impl<'a> ConditionOrderRoots<'a> {
    fn guard(path: &'a Clause) -> Self {
        Self { when_false: None, when_true: path }
    }

    fn cases(value: &'a Condition) -> Self {
        Self { when_false: Some(&value.cases[0]), when_true: &value.cases[1] }
    }

    fn relation(value: &'a RelationPath) -> Self {
        match value {
            RelationPath::Guard(path) => Self::guard(path),
            RelationPath::Cases(value) => Self::cases(value),
        }
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.condition_index::condition_node_ids"]
    fn canonical_ids(stack: &mut TraversalStack, graph: Slot, keep_pairs: u32);
    #[link_name = "bootstrap.condition_index::condition_node_index"]
    fn canonical_index(graph: Address, key: usize) -> usize;
    #[link_name = "bootstrap.condition_index::condition_seal"]
    fn canonical_seal(graph: Slot) -> ConditionNodes;
    #[link_name = "bootstrap.condition_index::condition_graph_drop"]
    fn canonical_drop(graph: Slot);
    #[link_name = "bootstrap.condition_codec::write_proof_condition"]
    fn write_proof_condition(cases: &[Clause; 2], output: Slot, append: Append);
    #[link_name = "bootstrap.condition_codec::read_proof_condition"]
    fn read_proof_condition(input: Bytes, position: *mut usize, output: *mut Condition) -> ConditionRead;
    #[link_name = "bootstrap.condition_order::equal_condition_structure"]
    fn equal(left: ConditionOrderRoots<'_>, right: ConditionOrderRoots<'_>) -> bool;
    #[link_name = "bootstrap.condition_order::compare_proof_condition"]
    fn compare(left: ConditionOrderRoots<'_>, right: ConditionOrderRoots<'_>) -> i32;
    #[link_name = "bootstrap.condition_order::compare_clause_order"]
    fn compare_clause(left: &Clause, right: &Clause) -> i32;
    #[link_name = "bootstrap.condition_order::equal_relation_paths"]
    fn same_relation(left: ConditionOrderRoots<'_>, right: ConditionOrderRoots<'_>) -> bool;
    #[link_name = "bootstrap.condition_order::compare_relation_path_order"]
    fn compare_relation(left: ConditionOrderRoots<'_>, right: ConditionOrderRoots<'_>) -> i32;
}

impl CanonicalGraph<'_> {
    pub(crate) fn index(&self, key: usize) -> usize {
        unsafe { canonical_index(address(self), key) }
    }

    pub(crate) fn len(&self) -> usize {
        self.nodes.count
    }

    pub(crate) fn seal(&mut self) -> ConditionNodes {
        unsafe { canonical_seal(slot(self)) }
    }
}

impl Drop for CanonicalGraph<'_> {
    fn drop(&mut self) {
        unsafe { canonical_drop(slot(self)) };
    }
}

pub(crate) fn node_ids<'a>(
    roots: impl IntoIterator<Item = &'a Clause>,
    keep_pairs: bool,
) -> CanonicalGraph<'a> {
    let mut pending = ClausePostorder::new(roots);
    let mut graph = CanonicalGraph::default();
    unsafe { canonical_ids(&mut pending.stack, slot(&mut graph), u32::from(keep_pairs)) };
    graph
}

pub(crate) fn equal_clause(left: &Clause, right: &Clause) -> bool {
    unsafe { equal(ConditionOrderRoots::guard(left), ConditionOrderRoots::guard(right)) }
}

pub(crate) fn equal_condition(left: &Condition, right: &Condition) -> bool {
    unsafe { equal(ConditionOrderRoots::cases(left), ConditionOrderRoots::cases(right)) }
}

pub(crate) fn equal_relation(left: &RelationPath, right: &RelationPath) -> bool {
    unsafe { same_relation(ConditionOrderRoots::relation(left), ConditionOrderRoots::relation(right)) }
}

pub(crate) fn order(left: &Condition, right: &Condition) -> std::cmp::Ordering {
    unsafe { compare(ConditionOrderRoots::cases(left), ConditionOrderRoots::cases(right)) }.cmp(&0)
}

pub(crate) fn order_clause(left: &Clause, right: &Clause) -> std::cmp::Ordering {
    unsafe { compare_clause(left, right) }.cmp(&0)
}

pub(crate) fn order_relation(left: &RelationPath, right: &RelationPath) -> std::cmp::Ordering {
    unsafe { compare_relation(ConditionOrderRoots::relation(left), ConditionOrderRoots::relation(right)) }.cmp(&0)
}

pub(crate) fn write_condition(condition: &Condition, output: Slot) {
    unsafe { write_proof_condition(&condition.cases, output, append) };
}

const INVALID_REFERENCE: &str = "模块条件节点引用无效";

pub(crate) unsafe extern "C" fn invalid_reference(context: Slot) -> ReadStatus {
    unsafe { contracts::fail(context, INVALID_REFERENCE) }
}

impl ConditionRead {
    fn check(self) -> crate::codec::Result<()> {
        if let Some(message) = self.wire.message() {
            return Err(message.into());
        }
        if self.invalid_reference != 0 {
            return Err(INVALID_REFERENCE.into());
        }
        Ok(())
    }
}

impl Native for Condition {
    fn empty() -> Self {
        Self::constant(false)
    }

    unsafe fn write(&self, output: Slot) {
        write_condition(self, output);
    }

    unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
        let (bytes, position) = unsafe { contracts::input(context) };
        let mut condition = MaybeUninit::uninit();
        let result = unsafe { read_proof_condition(bytes, position, condition.as_mut_ptr()) };
        let decoded = result.check().map(|()| unsafe { condition.assume_init() });
        unsafe { contracts::finish(context, decoded, output) }
    }
}

crate::codec::contracts::codec!(Condition);

#[derive(Clone)]
#[repr(C)]
pub(crate) struct Condition {
    // false／true 的条件图保留析取，实参代入后才提取各路径共有的事实。
    pub(crate) cases: [Clause; 2],
}
impl Default for Condition {
    fn default() -> Self {
        Self {
            cases: std::array::from_fn(|_| Clause::facts(Facts::new())),
        }
    }
}
unsafe extern "C" {
    #[link_name = "bootstrap.canonical_terms::canonical_clause"]
    fn canonical_clause(root: &Clause) -> std::ptr::NonNull<StoredClause>;

    #[link_name = "bootstrap.condition_evaluation::negate_graph"]
    fn negate_graph(root: &Clause) -> std::ptr::NonNull<StoredClause>;
    #[link_name = "bootstrap.condition_evaluation::execution_condition"]
    fn execution_condition(root: &Clause) -> Condition;
}

#[repr(transparent)]
pub(crate) struct Clause(pub(crate) std::ptr::NonNull<StoredClause>);

#[derive(Clone, Copy)]
#[repr(u32)]
enum StoredClauseKind {
    Impossible,
    Facts,
    Both,
    Either,
    Branch,
    Condition,
}

#[repr(C)]
pub(crate) struct StoredClause {
    kind: StoredClauseKind,
    truth: u32,
}

#[repr(C)]
struct ClausePair {
    first: Clause,
    second: Clause,
}

#[repr(C)]
struct StoredBranch {
    parent: Clause,
    condition: SharedCondition,
}

// B holds the initialized immutable payload until the last atomic strong release.
unsafe impl Send for Clause {}
unsafe impl Sync for Clause {}

#[repr(transparent)]
pub(crate) struct SharedCondition(pub(crate) std::ptr::NonNull<StoredClause>);

// A shared condition uses the same allocation and strong references as a clause.
unsafe impl Send for SharedCondition {}
unsafe impl Sync for SharedCondition {}

impl SharedCondition {
    pub(crate) fn raw(&self) -> *mut std::ffi::c_void {
        self.0.as_ptr().cast()
    }

    pub(crate) fn into_raw(self) -> *mut std::ffi::c_void {
        ManuallyDrop::new(self).raw()
    }

    pub(crate) fn key(&self) -> usize {
        self.raw() as usize
    }

}

impl std::ops::Deref for SharedCondition {
    type Target = Condition;

    fn deref(&self) -> &Condition {
        // For a Condition node the tail holds its two actual Clause handles.
        unsafe { &*self.0.as_ptr().add(1).cast::<Condition>() }
    }
}

impl Clone for SharedCondition {
    fn clone(&self) -> Self {
        unsafe { clause_retain(self.raw()) };
        Self(self.0)
    }
}

impl Drop for SharedCondition {
    fn drop(&mut self) {
        unsafe { clause_release(self.raw()) };
    }
}

pub(crate) struct ClauseIdentity(*mut std::ffi::c_void);

// A pin keeps only the allocation address unique while a cache uses it.
unsafe impl Send for ClauseIdentity {}
unsafe impl Sync for ClauseIdentity {}
impl Drop for ClauseIdentity {
    fn drop(&mut self) {
        unsafe { clause_release_identity(self.0) };
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.clause_storage::clause_impossible"]
    fn clause_impossible() -> *mut StoredClause;
    #[link_name = "bootstrap.clause_storage::clause_facts"]
    fn clause_facts(facts: *mut Facts) -> *mut StoredClause;
    #[link_name = "bootstrap.clause_storage::clause_pair"]
    fn clause_pair(
        kind: StoredClauseKind,
        truth: u32,
        first: *mut std::ffi::c_void,
        second: *mut std::ffi::c_void,
    ) -> *mut StoredClause;
    #[link_name = "bootstrap.clause_storage::clause_retain"]
    fn clause_retain(payload: *mut std::ffi::c_void);
    #[link_name = "bootstrap.clause_storage::clause_retain_identity"]
    fn clause_retain_identity(payload: *mut std::ffi::c_void);
    #[link_name = "bootstrap.clause_storage::clause_release_identity"]
    fn clause_release_identity(payload: *mut std::ffi::c_void);
    #[link_name = "bootstrap.clause_storage::clause_release"]
    fn clause_release(payload: *mut std::ffi::c_void);
}

impl Clone for Clause {
    fn clone(&self) -> Self {
        unsafe { clause_retain(self.raw()) };
        Self(self.0)
    }
}
impl Default for Clause {
    fn default() -> Self {
        Self::facts(Facts::new())
    }
}
pub(crate) enum ClauseNode<'a> {
    Impossible,
    Facts(&'a Facts),
    Both(&'a Clause, &'a Clause),
    Either(&'a Clause, &'a Clause),
    Branch(&'a Clause, &'a SharedCondition, bool),
}

impl Drop for Clause {
    fn drop(&mut self) {
        unsafe { clause_release(self.raw()) };
    }
}
#[repr(C)]
#[derive(Default)]
pub(crate) struct TraversalStack {
    records: *mut std::ffi::c_void,
    length: usize,
    capacity: usize,
}

pub(crate) struct ClausePostorder<'a> {
    stack: TraversalStack,
    roots: std::marker::PhantomData<&'a Clause>,
}

unsafe extern "C" {
    #[link_name = "bootstrap.clause_storage::clause_postorder_start"]
    fn postorder_start(stack: &mut TraversalStack, context: *mut std::ffi::c_void,
                       next: unsafe extern "C" fn(*mut std::ffi::c_void) -> *const std::ffi::c_void);
    #[link_name = "bootstrap.clause_storage::clause_postorder_next"]
    fn postorder_next(stack: &mut TraversalStack, context: *const std::ffi::c_void,
                      completed: unsafe extern "C" fn(*const std::ffi::c_void, *const std::ffi::c_void) -> u32)
                      -> *const std::ffi::c_void;
    #[link_name = "bootstrap.clause_storage::traversal_stack_drop"]
    fn traversal_stack_drop(stack: &mut TraversalStack);
}

impl<'a> ClausePostorder<'a> {
    pub(crate) fn new<I: IntoIterator<Item = &'a Clause>>(roots: I) -> Self {
        unsafe extern "C" fn next_root<'a, I: Iterator<Item = &'a Clause>>(context: *mut std::ffi::c_void) -> *const std::ffi::c_void {
            unsafe { &mut *context.cast::<I>() }.next().map_or(std::ptr::null(), |clause| std::ptr::from_ref(clause).cast())
        }
        let mut stack = Self {
            stack: TraversalStack::default(), roots: std::marker::PhantomData,
        };
        let mut roots = roots.into_iter();
        unsafe { postorder_start(&mut stack.stack, std::ptr::from_mut(&mut roots).cast(), next_root::<I::IntoIter>) };
        stack
    }

    pub(crate) fn next<F: Fn(usize) -> bool>(&mut self, completed: F) -> Option<&'a Clause> {
        unsafe extern "C" fn is_complete<F: Fn(usize) -> bool>(
            context: *const std::ffi::c_void,
            clause: *const std::ffi::c_void,
        ) -> u32 {
            let clause = unsafe { &*clause.cast::<Clause>() };
            let completed = unsafe { &*context.cast::<F>() };
            u32::from(completed(clause.key()))
        }
        // Every stored and returned pointer borrows one of the original roots
        // or its immutable children for the complete stack lifetime.
        unsafe { postorder_next(&mut self.stack, std::ptr::from_ref(&completed).cast(), is_complete::<F>).cast::<Clause>().as_ref() }
    }
}

impl Drop for TraversalStack {
    fn drop(&mut self) {
        unsafe { traversal_stack_drop(self) };
    }
}

// A source edge owns its established path. Reads may also supply an independent
// exclusion path from their execution or write history.
#[derive(Clone)]
#[repr(C, u32)]
pub(crate) enum RelationPath {
    Guard(Clause) = 0,
    Cases(Condition) = 1,
}

impl RelationPath {
    pub(crate) fn condition(&self) -> std::borrow::Cow<'_, Condition> {
        match self {
            Self::Guard(path) => std::borrow::Cow::Owned(Condition::guard(path.clone())),
            Self::Cases(value) => std::borrow::Cow::Borrowed(value),
        }
    }
}

impl PartialEq for RelationPath {
    fn eq(&self, other: &Self) -> bool {
        equal_relation(self, other)
    }
}
impl Eq for RelationPath {}
impl PartialOrd for RelationPath {
    fn partial_cmp(&self, other: &Self) -> Option<std::cmp::Ordering> {
        Some(self.cmp(other))
    }
}
impl Ord for RelationPath {
    fn cmp(&self, other: &Self) -> std::cmp::Ordering {
        order_relation(self, other)
    }
}

impl PartialEq for Clause {
    fn eq(&self, other: &Self) -> bool { equal_clause(self, other) }
}
impl Eq for Clause {}
impl PartialOrd for Clause {
    fn partial_cmp(&self, other: &Self) -> Option<std::cmp::Ordering> { Some(self.cmp(other)) }
}
impl Ord for Clause {
    fn cmp(&self, other: &Self) -> std::cmp::Ordering {
        order_clause(self, other)
    }
}

impl PartialEq for Condition {
    fn eq(&self, other: &Self) -> bool {
        equal_condition(self, other)
    }
}
impl Eq for Condition {}
impl PartialOrd for Condition {
    fn partial_cmp(&self,other:&Self)->Option<std::cmp::Ordering>{Some(self.cmp(other))}
}
impl Ord for Condition {
    fn cmp(&self,other:&Self)->std::cmp::Ordering {
        order(self, other)
    }
}


unsafe extern "C" {
    #[link_name = "bootstrap.clause_storage::checked_clause_facts"]
    fn checked_facts(value: *mut Facts) -> NonNull<StoredClause>;
    #[link_name = "bootstrap.clause_storage::combine_clause_both"]
    fn combine_both(left: Borrowed, right: Borrowed) -> NonNull<StoredClause>;
    #[link_name = "bootstrap.clause_storage::combine_clause_either"]
    fn combine_either(left: Borrowed, right: Borrowed) -> NonNull<StoredClause>;
    #[link_name = "bootstrap.clause_storage::combine_clause_branch"]
    fn combine_branch(parent: Borrowed, condition: Borrowed, truth: u32) -> NonNull<StoredClause>;
}

impl Clause {
    pub(crate) fn raw_facts(facts: Facts) -> Self {
        let mut transferred = ManuallyDrop::new(facts);
        let payload = unsafe { clause_facts(&mut *transferred) };
        Self(unsafe { std::ptr::NonNull::new_unchecked(payload) })
    }

    fn pair_node(kind: StoredClauseKind, truth: bool,
        first: *mut std::ffi::c_void, second: *mut std::ffi::c_void,
    ) -> std::ptr::NonNull<StoredClause> {
        let payload = unsafe { clause_pair(kind, u32::from(truth), first, second) };
        unsafe { std::ptr::NonNull::new_unchecked(payload) }
    }

    pub(crate) fn both_node(first: Clause, second: Clause) -> Self {
        Self(Self::pair_node(StoredClauseKind::Both, false, first.into_raw(), second.into_raw()))
    }

    pub(crate) fn either_node(first: Clause, second: Clause) -> Self {
        Self(Self::pair_node(StoredClauseKind::Either, false, first.into_raw(), second.into_raw()))
    }

    pub(crate) fn view(&self) -> ClauseNode<'_> {
        let header = unsafe { self.0.as_ref() };
        let fields = unsafe { self.0.as_ptr().add(1) };
        match header.kind {
            StoredClauseKind::Impossible => ClauseNode::Impossible,
            StoredClauseKind::Facts => ClauseNode::Facts(unsafe { &*fields.cast::<Facts>() }),
            StoredClauseKind::Branch => {
                let branch = unsafe { &*fields.cast::<StoredBranch>() };
                ClauseNode::Branch(&branch.parent, &branch.condition, header.truth != 0)
            }
            StoredClauseKind::Both | StoredClauseKind::Either => {
                let pair = unsafe { &*fields.cast::<ClausePair>() };
                if matches!(header.kind, StoredClauseKind::Both) {
                    ClauseNode::Both(&pair.first, &pair.second)
                } else {
                    ClauseNode::Either(&pair.first, &pair.second)
                }
            }
            StoredClauseKind::Condition => unreachable!("a condition handle is not a clause"),
        }
    }

    pub(crate) fn raw(&self) -> *mut std::ffi::c_void {
        self.0.as_ptr().cast()
    }
    pub(crate) fn into_raw(self) -> *mut std::ffi::c_void {
        ManuallyDrop::new(self).raw()
    }
    pub(crate) unsafe fn from_raw(payload: std::ptr::NonNull<std::ffi::c_void>) -> Self {
        Self(payload.cast())
    }
    pub(crate) fn same_node(&self, other: &Self) -> bool {
        self.raw() == other.raw()
    }
    pub(crate) fn retain_identity(&self) -> ClauseIdentity {
        let payload = self.raw();
        unsafe { clause_retain_identity(payload) };
        ClauseIdentity(payload)
    }

    pub(crate) fn negate(&self) -> Self { Self(unsafe { negate_graph(self) }) }
    pub(crate) fn impossible() -> Self {
        Self(unsafe { std::ptr::NonNull::new_unchecked(clause_impossible()) })
    }

    pub(crate) fn key(&self) -> usize {
        self.raw() as usize
    }
    pub(crate) fn canonical(&self) -> Self { Self(unsafe { canonical_clause(self) }) }
    pub(crate) fn facts(value: Facts) -> Clause {
        let mut owner = ManuallyDrop::new(value);
        Self(unsafe { checked_facts(&mut *owner) })
    }

    pub(crate) fn both(left: &Clause, right: &Clause) -> Clause {
        Self(unsafe { combine_both(left.raw(), right.raw()) })
    }

    pub(crate) fn either(left: &Clause, right: &Clause) -> Clause {
        Self(unsafe { combine_either(left.raw(), right.raw()) })
    }

    pub(crate) fn branch(parent: &Clause, condition: &SharedCondition, truth: bool) -> Clause {
        Self(unsafe { combine_branch(parent.raw(), condition.raw(), u32::from(truth)) })
    }

}

impl Condition {
    pub(crate) fn guard(path:Clause)->Self{Self{cases:[path.negate(),path]}}

    pub(crate) fn execution(path:&Clause)->Self {unsafe { execution_condition(path) }}

    pub(crate) fn paths(yes:Clause,no:Clause)->Self{Self{cases:[no,yes]}}

    pub(crate) fn path(&self, truth: bool) -> &Clause { &self.cases[usize::from(truth)] }

    pub(crate) fn constant(truth:bool)->Self{let mut value=Self::default();value.cases[usize::from(!truth)]=Clause::impossible();value}

    pub fn negate(mut self) -> Self {
        self.cases.swap(0, 1);
        self
    }

    pub(crate) fn shared(self) -> SharedCondition {
        let [no, yes] = self.cases;
        SharedCondition(Clause::pair_node(
            StoredClauseKind::Condition, false, no.into_raw(), yes.into_raw(),
        ))
    }
}
