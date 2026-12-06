//! Borrows numerical proof values and their existing codec buffers for B.
use super::*;
use crate::codec::contracts::{self, Address, Bytes, Native, Slot, address, append, slot};
use crate::module::codec::ReadStatus;

type Append = unsafe extern "C" fn(Slot, *const u8, usize);

unsafe extern "C" {
    #[link_name = "bootstrap.contract_codec::numeric_write_ranges"]
    fn write_ranges(intervals: *const BitRange, count: usize, output: Slot, append: Append);
    #[link_name = "bootstrap.contract_codec::numeric_read_ranges"]
    fn read_ranges(input: Bytes, position: *mut usize, output: Slot) -> ReadStatus;
}

impl Native for ScalarRanges {
    fn empty() -> Self {
        Self::empty()
    }

    unsafe fn write(&self, output: Slot) {
        unsafe { write_ranges(self.0.as_ptr(), self.0.len(), output, append) }
    }

    unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
        let (bytes, position) = unsafe { contracts::input(context) };
        unsafe { read_ranges(bytes, position, slot(&mut output.0)) }
    }
}
contracts::codec!(ScalarRanges);

use std::{ffi::c_void, ptr};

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
pub(super) struct ConditionNodes {
    pub(super) fields: *const c_void,
    pub(super) count: usize,
}

#[repr(C)]
#[derive(Default)]
pub(super) struct CanonicalGraph<'a> {
    nodes: GraphTree,
    identities: GraphIdentities,
    roots: std::marker::PhantomData<&'a Clause>,
}

#[repr(C)]
struct ConditionView {
    records: Address,
    width: usize,
    slots: u32,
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
    #[link_name = "bootstrap.condition_codec::encode_conditions"]
    fn encode_conditions(source: ConditionView, output: Slot, append: Append);
    #[link_name = "bootstrap.condition_codec::decode_conditions"]
    fn decode_conditions(input: Bytes, position: *mut usize, output: Slot) -> ConditionRead;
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
    pub(super) fn index(&self, key: usize) -> usize {
        unsafe { canonical_index(address(self), key) }
    }

    pub(super) fn len(&self) -> usize {
        self.nodes.count
    }

    pub(super) fn seal(&mut self) -> ConditionNodes {
        unsafe { canonical_seal(slot(self)) }
    }
}

impl Drop for CanonicalGraph<'_> {
    fn drop(&mut self) {
        unsafe { canonical_drop(slot(self)) };
    }
}

pub(super) fn node_ids<'a>(
    roots: impl IntoIterator<Item = &'a Clause>,
    keep_pairs: bool,
) -> CanonicalGraph<'a> {
    let mut pending = ClausePostorder::new(roots);
    let mut graph = CanonicalGraph::default();
    unsafe { canonical_ids(&mut pending.stack, slot(&mut graph), u32::from(keep_pairs)) };
    graph
}

pub(super) fn equal_clause(left: &Clause, right: &Clause) -> bool {
    unsafe { equal(ConditionOrderRoots::guard(left), ConditionOrderRoots::guard(right)) }
}

pub(super) fn equal_condition(left: &Condition, right: &Condition) -> bool {
    unsafe { equal(ConditionOrderRoots::cases(left), ConditionOrderRoots::cases(right)) }
}

pub(super) fn equal_relation(left: &RelationPath, right: &RelationPath) -> bool {
    unsafe { same_relation(ConditionOrderRoots::relation(left), ConditionOrderRoots::relation(right)) }
}

pub(super) fn order(left: &Condition, right: &Condition) -> std::cmp::Ordering {
    unsafe { compare(ConditionOrderRoots::cases(left), ConditionOrderRoots::cases(right)) }.cmp(&0)
}

pub(super) fn order_clause(left: &Clause, right: &Clause) -> std::cmp::Ordering {
    unsafe { compare_clause(left, right) }.cmp(&0)
}

pub(super) fn order_relation(left: &RelationPath, right: &RelationPath) -> std::cmp::Ordering {
    unsafe { compare_relation(ConditionOrderRoots::relation(left), ConditionOrderRoots::relation(right)) }.cmp(&0)
}

pub(super) fn write_conditions(conditions: &ConditionSlots, output: Slot) {
    let source = ConditionView {
        records: conditions.as_ptr().cast(),
        width: conditions.len(),
        slots: 1,
    };
    unsafe { encode_conditions(source, output, append) };
}

pub(super) fn write_condition(condition: &Condition, output: Slot) {
    let source = ConditionView {
        records: ptr::from_ref(&condition.cases).cast(),
        width: 1,
        slots: 0,
    };
    unsafe { encode_conditions(source, output, append) };
}

pub(super) unsafe fn read_conditions(context: Slot) -> crate::codec::Result<ConditionSlots> {
    let (bytes, position) = unsafe { contracts::input(context) };
    let mut output = ConditionSlots::new();
    let result = unsafe { decode_conditions(bytes, position, slot(&mut output)) };
    if let Some(message) = result.wire.message() {
        return Err(message.into());
    }
    if result.invalid_reference != 0 {
        return Err("模块条件节点引用无效".into());
    }
    Ok(output)
}
