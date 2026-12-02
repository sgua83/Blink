//! Typed access to the initialized rows of the Blink-owned proof range column.
use super::ScalarRanges;
use crate::codec::{ReadStatus, contracts::{self, Native, Slot}};
use std::{mem::ManuallyDrop, ops::{Deref, DerefMut}, ptr, slice};

#[repr(C)]
pub(super) struct ProofRanges {
    rows: *mut ScalarRanges,
    count: usize,
    capacity: usize,
}

// Blink exclusively owns the allocation. Slice borrows cover initialized rows.
unsafe impl Send for ProofRanges {}
unsafe impl Sync for ProofRanges {}

unsafe extern "C" {
    #[link_name = "bootstrap.proof_ranges::proof_range_column_reserve"]
    fn reserve(owner: &mut ProofRanges, width: usize);
    #[link_name = "bootstrap.proof_ranges::proof_range_column_resize"]
    fn resize(owner: &mut ProofRanges, width: usize, full: bool) -> *mut ScalarRanges;
    #[link_name = "bootstrap.proof_ranges::proof_range_column_push"]
    fn push(owner: &mut ProofRanges, source: &mut ScalarRanges);
    #[link_name = "bootstrap.proof_ranges::proof_range_column_copy"]
    fn copy(source: &ProofRanges, output: &mut ProofRanges);
    #[link_name = "bootstrap.proof_ranges::proof_range_column_repeat"]
    fn repeat(output: &mut ProofRanges, source: &ScalarRanges, width: usize);
    #[link_name = "bootstrap.proof_ranges::proof_range_column_clear"]
    fn clear(owner: &mut ProofRanges);
}

impl ProofRanges {
    pub(super) fn with_capacity(width: usize) -> Self {
        let mut output = Self::default();
        unsafe { reserve(&mut output, width) };
        output
    }

    pub(super) fn repeated(range: &ScalarRanges, width: usize) -> Self {
        let mut output = Self::default();
        unsafe { repeat(&mut output, range, width) };
        output
    }

    pub(super) fn resize_full(&mut self, width: usize) {
        unsafe { resize(self, width, true) };
    }

    pub(super) fn resize_empty(&mut self, width: usize) {
        unsafe { resize(self, width, false) };
    }

    pub(super) fn push(&mut self, value: ScalarRanges) {
        let mut moving = ManuallyDrop::new(value);
        unsafe { push(self, &mut moving) };
    }
}

impl Default for ProofRanges {
    fn default() -> Self {
        Self { rows: ptr::null_mut(), count: 0, capacity: 0 }
    }
}

impl Clone for ProofRanges {
    fn clone(&self) -> Self {
        let mut output = Self::default();
        unsafe { copy(self, &mut output) };
        output
    }
}

impl Drop for ProofRanges {
    fn drop(&mut self) {
        unsafe { clear(self) };
    }
}

impl Deref for ProofRanges {
    type Target = [ScalarRanges];

    fn deref(&self) -> &Self::Target {
        if self.count == 0 { return &[]; }
        unsafe { slice::from_raw_parts(self.rows, self.count) }
    }
}

impl DerefMut for ProofRanges {
    fn deref_mut(&mut self) -> &mut Self::Target {
        if self.count == 0 { return &mut []; }
        unsafe { slice::from_raw_parts_mut(self.rows, self.count) }
    }
}

impl Extend<ScalarRanges> for ProofRanges {
    fn extend<T: IntoIterator<Item = ScalarRanges>>(&mut self, values: T) {
        for value in values {
            self.push(value);
        }
    }
}

impl FromIterator<ScalarRanges> for ProofRanges {
    fn from_iter<T: IntoIterator<Item = ScalarRanges>>(values: T) -> Self {
        let values = values.into_iter();
        let mut output = Self::with_capacity(values.size_hint().0);
        output.extend(values);
        output
    }
}

impl<const N: usize> From<[ScalarRanges; N]> for ProofRanges {
    fn from(values: [ScalarRanges; N]) -> Self {
        values.into_iter().collect()
    }
}

impl Native for ProofRanges {
    fn empty() -> Self {
        Self::default()
    }

    unsafe fn write(&self, output: Slot) {
        unsafe { contracts::write_slice(self, output) }
    }

    unsafe fn read(input: Slot, output: &mut Self) -> ReadStatus {
        unsafe { contracts::read_elements(input, &mut |value| output.push(value)) }
    }
}
