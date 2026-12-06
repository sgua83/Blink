//! Temporary public-contract normalization. The resulting facts still belong
//! to the original Clause/Condition; no decision state survives the encoder.
use super::*;
mod native;
use std::{ffi::c_void, mem::MaybeUninit, ptr};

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

#[repr(C)]
struct ProofBorrowSpan {
    data: *mut c_void,
    count: usize,
    stride: usize,
}

impl ProofBorrowSpan {
    fn of<T>(items: &mut [T]) -> Self {
        Self { data: items.as_mut_ptr().cast(), count: items.len(), stride: size_of::<T>() }
    }
}

#[repr(C)]
struct ProofContractHost {
    clause: unsafe extern "C" fn(*mut Normalizer, std::mem::ManuallyDrop<Clause>) -> Clause,
    borrow: unsafe extern "C" fn(*mut Normalizer, *mut c_void),
    storage: unsafe extern "C" fn(*mut c_void) -> *mut c_void,
}

unsafe extern "C" {
    #[link_name = "bootstrap.condition_slots::normalize_public_proof"]
    fn normalize_public_proof(
        slots: &mut ConditionSlots, views: ProofBorrowSpan, addresses: ProofBorrowSpan,
        context: *mut Normalizer, host: ProofContractHost,
    );
}

unsafe extern "C" fn normalize_borrow_field(normal: *mut Normalizer, borrow: *mut c_void) {
    unsafe { &mut *borrow.cast::<view::Borrow>() }.normalize_contract(unsafe { &mut *normal });
}

unsafe extern "C" fn address_storage_borrow(slot: *mut c_void) -> *mut c_void {
    use super::super::address::Identity;
    match unsafe { &mut *slot.cast::<Option<Identity>>() } {
        Some(Identity::Storage(borrow)) => ptr::from_mut(borrow).cast(),
        _ => ptr::null_mut(),
    }
}

// Storage layout shared with bootstrap.contract_codec::ContractNormalizer.
#[repr(C)]
pub(in crate::check) struct Normalizer {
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
    pub(in crate::check) fn new() -> Self {
        let mut storage = MaybeUninit::uninit();
        unsafe {
            start_normalizer(storage.as_mut_ptr());
            storage.assume_init()
        }
    }

    #[cfg(feature = "compiler")]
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
    pub(in crate::check) unsafe extern "C" fn normalize_borrowed_clause(
        normal: *mut Self, clause: std::mem::ManuallyDrop<Clause>,
    ) -> Clause {
        unsafe { &mut *normal }.clause(&clause)
    }

    pub(in crate::check) fn proof(&mut self, proof: &mut Proof) {
        let host = ProofContractHost {
            clause: Self::normalize_borrowed_clause,
            borrow: normalize_borrow_field,
            storage: address_storage_borrow,
        };
        unsafe {
            normalize_public_proof(
                &mut proof.conditions, ProofBorrowSpan::of(&mut proof.views),
                ProofBorrowSpan::of(&mut proof.addresses), self, host,
            )
        };
    }
    pub(in crate::check) fn origin(&mut self,origin:&mut super::super::address::Origin) {
        use super::super::address::{Identity,Root};
        match &mut origin.root {
            Root::Resource{borrow,..}|Root::Dataset{borrow,..}|Root::Derived(borrow)=>borrow.normalize_contract(self),
            Root::External(Identity::Storage(borrow))=>borrow.normalize_contract(self),_=>{},
        }
    }
}
