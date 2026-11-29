//! Temporary public-contract normalization. The resulting facts still belong
//! to the original Clause/Condition; no decision state survives the encoder.
use super::*;
mod native;
use std::{ffi::c_void, ptr};

#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
// Typed bounds already use the scalar ordered-bit domain, including floats.
enum Variable { Range(ValueIdentity, Scalar), Atom(Fact) }
impl Variable {
    fn end(self) -> u128 { match self { Self::Range(_, scalar) => u128::from(scalar.bit_mask())+1, Self::Atom(_) => 2 } }
}
#[derive(Default)]
#[repr(C)]
struct DescriptionTree {
    records: *mut c_void,
    root: usize,
    count: usize,
    capacity: usize,
}

impl Drop for DescriptionTree {
    fn drop(&mut self) {
        unsafe { super::facts::clear_tree(ptr::from_mut(self).cast()) };
    }
}

#[derive(Default)]
#[repr(C)]
struct Descriptions {
    scalars: DescriptionTree,
    lengths: DescriptionTree,
}

pub(in crate::check) struct Normalizer {
    descriptions: Descriptions,
    decisions: native::DecisionTree,
    operations: native::OperationMemo,
    memo: native::ClauseMemo,
}
impl Normalizer {
    pub(in crate::check) fn new() -> Self {
        Self { descriptions: Descriptions::default(), decisions: native::DecisionTree::default(),
            operations:native::OperationMemo::default(), memo: native::ClauseMemo::new() }
    }
    pub(in crate::check) fn storage(&self) -> crate::compiler::ConditionStorage {
        use crate::compiler::{AnalysisStorage, ConditionStorage};
        ConditionStorage {
            decisions: self.decisions.storage(),
            // Numbered records also form the index, so there is no separate allocation.
            unique: AnalysisStorage::entries::<(), ()>(0, None),
            operations: self.operations.storage(),
            negatives: self.memo.negatives.storage(),
            imported: self.memo.imported.storage(),
            emitted: self.memo.emitted.storage(),
        }
    }

    pub(in crate::check) unsafe fn descriptions(owner: *mut Self) -> *mut c_void {
        // The describe pass exclusively uses this subobject before normalizing anything.
        unsafe { (&raw mut (*owner).descriptions).cast() }
    }
    fn node(&mut self,variable:Variable,cells:Vec<native::DecisionCell>)->usize {native::node(self,variable,cells)}
    fn operation(&mut self,a:usize,b:usize,or:bool)->usize {native::operation(self,a,b,or)}
    fn not(&mut self,root:usize)->usize {native::not(self,root)}
    fn fact(&mut self,fact:Fact)->usize {native::fact(self,fact)}
    fn import(&mut self,root:&Clause)->usize {native::import(self,root)}
    fn emit(&mut self,root:usize)->Clause {native::emit(self,root)}
    pub(in crate::check) fn clause(&mut self,value:&Clause)->Clause { let root=self.import(value);self.emit(root) }
    pub(in crate::check) fn condition(&mut self,value:&Condition)->Condition { Condition {cases:value.cases.each_ref().map(|case|self.clause(case))} }
    pub(in crate::check) fn union(&mut self,a:&Condition,b:&Condition)->Condition {native::union(self,a,b)}
    pub(in crate::check) fn proof(&mut self,proof:&mut Proof) {
        for component in 0..proof.conditions.len() {
            if let Some(condition) = proof.component_condition(component) {
                let normalized = self.condition(condition);
                proof.conditions.set(component, Some(normalized.shared()));
            }
        }
        for borrow in &mut proof.views{borrow.normalize_contract(self);}
        for identity in proof.addresses.iter_mut().flatten(){if let super::super::address::Identity::Storage(borrow)=identity{borrow.normalize_contract(self);}}
    }
    pub(in crate::check) fn origin(&mut self,origin:&mut super::super::address::Origin) {
        use super::super::address::{Identity,Root};
        match &mut origin.root {
            Root::Resource{borrow,..}|Root::Dataset{borrow,..}|Root::Derived(borrow)=>borrow.normalize_contract(self),
            Root::External(Identity::Storage(borrow))=>borrow.normalize_contract(self),_=>{},
        }
    }
}
