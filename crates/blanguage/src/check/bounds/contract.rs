//! Temporary public-contract normalization. The resulting facts still belong
//! to the original Clause/Condition; no decision state survives the encoder.
use super::conditions::{Clause, Condition};
use std::{ffi::c_void, mem::MaybeUninit};

#[repr(C)]
struct StorageTree {
    records: *mut c_void,
    root: usize,
    count: usize,
    capacity: usize,
}

#[repr(C)]
struct StorageTable {
    entries: *mut c_void,
    count: usize,
    capacity: usize,
}

#[cfg(feature = "compiler")]
impl StorageTable {
    fn entries_storage(&self) -> crate::compiler::AnalysisStorage {
        crate::compiler::AnalysisStorage::entries::<usize, usize>(self.count, Some(self.capacity))
    }
}

#[repr(C)]
struct Descriptions {
    scalars: StorageTree,
    lengths: StorageTree,
}

#[repr(C)]
struct ClauseMemo {
    imported: StorageTable,
    emitted: StorageTable,
    negatives: StorageTable,
}

// Storage layout shared with bootstrap.contract_codec::ContractNormalizer.
#[repr(C)]
pub(crate) struct Normalizer {
    descriptions: Descriptions,
    decisions: StorageTree,
    operations: StorageTable,
    memo: ClauseMemo,
}

// B exclusively owns all allocations inside Normalizer and mutates them only under &mut self.
unsafe impl Send for Normalizer {}
unsafe impl Sync for Normalizer {}

unsafe extern "C" {
    #[link_name = "bootstrap.contract_codec::start_contract_normalizer"]
    fn start_normalizer(storage: *mut Normalizer);
    #[link_name = "bootstrap.contract_codec::drop_contract_normalizer"]
    fn drop_normalizer(storage: &mut Normalizer);
    #[link_name = "bootstrap.condition_contract::contract_normalize_clause"]
    fn normalize_clause(normal: &mut Normalizer, value: &Clause) -> Clause;
    #[link_name = "bootstrap.condition_contract::contract_normalize_pair"]
    fn normalize_pair(normal: &mut Normalizer, left: &Clause, right: &Clause, either: u32) -> Clause;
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
            decisions: AnalysisStorage {
                len: self.decisions.count,
                capacity: Some(self.decisions.capacity),
                element_bytes: std::mem::size_of::<[usize; 5]>(),
            },
            // Numbered records also form the index, so there is no separate allocation.
            unique: AnalysisStorage::entries::<(), ()>(0, None),
            operations: AnalysisStorage {
                len: self.operations.count,
                capacity: Some(self.operations.capacity),
                element_bytes: std::mem::size_of::<[usize; 4]>(),
            },
            negatives: self.memo.negatives.entries_storage(),
            imported: self.memo.imported.entries_storage(),
            emitted: self.memo.emitted.entries_storage(),
        }
    }

    pub(crate) unsafe fn descriptions(owner: *mut Self) -> *mut c_void {
        // The describe pass exclusively uses this subobject before normalizing anything.
        unsafe { (&raw mut (*owner).descriptions).cast() }
    }

    pub(crate) fn clause(&mut self, value: &Clause) -> Clause {
        unsafe { normalize_clause(self, value) }
    }

    pub(crate) fn condition(&mut self, value: &Condition) -> Condition {
        Condition { cases: value.cases.each_ref().map(|case| self.clause(case)) }
    }

    pub(crate) fn union(&mut self, a: &Condition, b: &Condition) -> Condition {
        unsafe {
            Condition {
                cases: [
                    normalize_pair(self, &a.cases[0], &b.cases[0], 0),
                    normalize_pair(self, &a.cases[1], &b.cases[1], 1),
                ],
            }
        }
    }

    pub(crate) unsafe extern "C" fn normalize_borrowed_clause(
        normal: *mut Self, clause: std::mem::ManuallyDrop<Clause>,
    ) -> Clause {
        unsafe { &mut *normal }.clause(&clause)
    }
}
