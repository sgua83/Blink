//! Temporary public-contract normalization. The resulting facts still belong
//! to the original Clause/Condition; no decision state survives the encoder.
use super::{Fact, ValueIdentity, conditions::{Clause, Condition}, tree::Facts};
use crate::ir::Scalar;
#[path = "contract/native.rs"]
mod native;
use std::{ffi::c_void, mem::MaybeUninit};

// The B owner compares this C layout using the existing identity and fact keys.
#[derive(Clone, Copy)]
#[repr(C, u32)]
enum Variable { Range(ValueIdentity, Scalar), Atom(Fact) }
impl Variable {
    fn end(self) -> u128 { match self { Self::Range(_, scalar) => u128::from(scalar.bit_mask())+1, Self::Atom(_) => 2 } }
}
#[repr(C)]
struct DescriptionTree {
    records: *mut c_void,
    root: usize,
    count: usize,
    capacity: usize,
}

#[repr(C)]
struct Descriptions {
    scalars: DescriptionTree,
    lengths: DescriptionTree,
}

// Storage layout shared with bootstrap.contract_codec::ContractNormalizer.
#[repr(C)]
pub(crate) struct Normalizer {
    descriptions: Descriptions,
    decisions: native::DecisionTree,
    operations: native::OperationMemo,
    memo: native::ClauseMemo,
}
unsafe extern "C" {
    #[link_name = "bootstrap.contract_codec::start_contract_normalizer"]
    fn start_normalizer(storage: *mut Normalizer);
    #[link_name = "bootstrap.contract_codec::drop_contract_normalizer"]
    fn drop_normalizer(storage: &mut Normalizer);
}

impl Drop for Normalizer {
    fn drop(&mut self) {
        unsafe { drop_normalizer(self) };
    }
}

impl Normalizer {
    pub(crate) fn new() -> Self {
        let mut storage = MaybeUninit::uninit();
        unsafe {
            start_normalizer(storage.as_mut_ptr());
            storage.assume_init()
        }
    }

    #[cfg(feature = "compiler")]
    pub(crate) fn storage(&self) -> crate::compiler::ConditionStorage {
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

    pub(crate) unsafe fn descriptions(owner: *mut Self) -> *mut c_void {
        // The describe pass exclusively uses this subobject before normalizing anything.
        unsafe { (&raw mut (*owner).descriptions).cast() }
    }
    fn node(&mut self,variable:Variable,cells:Vec<native::DecisionCell>)->usize {native::node(self,variable,cells)}
    fn operation(&mut self,a:usize,b:usize,or:bool)->usize {native::operation(self,a,b,or)}
    fn not(&mut self,root:usize)->usize {native::not(self,root)}
    fn fact(&mut self,fact:Fact)->usize {native::fact(self,fact)}
    fn import(&mut self,root:&Clause)->usize {native::import(self,root)}
    fn emit(&mut self,root:usize)->Clause {native::emit(self,root)}
    pub(crate) fn clause(&mut self,value:&Clause)->Clause { let root=self.import(value);self.emit(root) }
    pub(crate) fn condition(&mut self,value:&Condition)->Condition { Condition {cases:value.cases.each_ref().map(|case|self.clause(case))} }
    pub(crate) fn union(&mut self,a:&Condition,b:&Condition)->Condition {native::union(self,a,b)}
    pub(crate) unsafe extern "C" fn normalize_borrowed_clause(
        normal: *mut Self, clause: std::mem::ManuallyDrop<Clause>,
    ) -> Clause {
        unsafe { &mut *normal }.clause(&clause)
    }
}
