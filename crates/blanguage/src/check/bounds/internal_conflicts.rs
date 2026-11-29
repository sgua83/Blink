//! B owns the original equality roots, alias table and contradiction checks.
use super::{EqualityRoots, Fact, Facts};
use std::{ffi::c_void, mem::MaybeUninit};

#[repr(C)]
struct ConflictTree {
    records: *mut c_void,
    root: usize,
    count: usize,
    capacity: usize,
}

#[repr(C)]
pub(super) struct Prepared {
    roots: ConflictTree,
    aliases: ConflictTree,
}

unsafe extern "C" {
    #[link_name = "bootstrap.numeric_bounds::prepare_conflicts"]
    fn prepare(owner: *mut Prepared, facts: &Facts);
    #[link_name = "bootstrap.numeric_bounds::prepared_conflict"]
    fn prepared(owner: &Prepared, facts: &Facts) -> u32;
    #[link_name = "bootstrap.numeric_bounds::prepared_insert_conflict_fact"]
    fn insert(owner: &mut Prepared, fact: &Fact) -> u32;
    #[link_name = "bootstrap.numeric_bounds::prepared_remove_conflict_fact"]
    fn remove(owner: &mut Prepared, fact: &Fact);
    #[link_name = "bootstrap.numeric_bounds::release_prepared_conflicts"]
    fn release(owner: &mut Prepared);
    #[link_name = "bootstrap.numeric_bounds::contradictory_facts"]
    fn check(facts: &Facts) -> u32;
    #[link_name = "bootstrap.numeric_bounds::contradictory_with_roots"]
    fn check_roots(facts: &Facts, roots: &EqualityRoots) -> u32;
}

impl Prepared {
    pub(super) fn new(facts: &Facts) -> Self {
        let mut result = MaybeUninit::uninit();
        unsafe {
            prepare(result.as_mut_ptr(), facts);
            result.assume_init()
        }
    }

    pub(super) fn insert(&mut self, fact: Fact) -> bool {
        unsafe { insert(self, &fact) != 0 }
    }

    pub(super) fn remove(&mut self, fact: Fact) {
        unsafe { remove(self, &fact) }
    }

    pub(super) fn conflict(&self, facts: &Facts) -> bool {
        unsafe { prepared(self, facts) != 0 }
    }
}

impl Drop for Prepared {
    fn drop(&mut self) {
        unsafe { release(self) }
    }
}

pub(super) fn contradictory(facts: &Facts) -> bool {
    unsafe { check(facts) != 0 }
}

pub(super) fn conflict(facts: &Facts, roots: &EqualityRoots) -> bool {
    unsafe { check_roots(facts, roots) != 0 }
}
