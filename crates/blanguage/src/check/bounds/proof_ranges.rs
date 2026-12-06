//! Typed access to the initialized rows of the Blink-owned proof range column.
use crate::ir::scalar_ranges::{BitRange as Range, Pair};
use crate::codec::{ReadStatus, contracts::{self, Bytes, Native, Slot, append, slot}};
use std::{mem::ManuallyDrop, ops::{Deref, DerefMut}, ptr, slice};

#[derive(Clone)]
#[repr(transparent)]
pub(crate) struct ScalarRanges(pub(crate) RangeStorage);

impl Default for ScalarRanges {
    fn default() -> Self {
        let mut storage = RangeStorage::empty();
        unsafe { all(storage.slot()) };
        Self(storage)
    }
}

impl ScalarRanges {
    pub(crate) fn empty() -> Self {
        Self(RangeStorage::empty())
    }

    pub(crate) fn to_pairs(&self) -> Vec<Pair> {
        self.0.to_pairs()
    }

    pub(crate) fn records(&self) -> &[Range] {
        self.0.as_slice()
    }
}

/// B owns this physical layout. The payload holds one interval inline or the
/// heap capacity and record address once more than one interval is present.
#[repr(C)]
pub(crate) struct RangeStorage {
    count: usize,
    payload: Range,
}

impl RangeStorage {
    pub(crate) fn empty() -> Self {
        Self { count: 0, payload: Range::default() }
    }

    pub(crate) fn as_slice(&self) -> &[Range] {
        match self.count {
            0 => &[],
            1 => slice::from_ref(&self.payload),
            count => unsafe {
                slice::from_raw_parts(ptr::with_exposed_provenance(self.payload.upper as usize), count)
            },
        }
    }

    pub(crate) fn to_pairs(&self) -> Vec<Pair> {
        self.as_slice().iter().copied().map(Pair::from).collect()
    }

    pub(crate) fn slot(&mut self) -> Slot {
        ptr::from_mut(self).cast()
    }
}

impl Deref for RangeStorage {
    type Target = [Range];
    fn deref(&self) -> &Self::Target {
        self.as_slice()
    }
}

impl PartialEq for RangeStorage {
    fn eq(&self, other: &Self) -> bool {
        self.as_slice() == other.as_slice()
    }
}

impl Clone for RangeStorage {
    fn clone(&self) -> Self {
        let mut result = Self::empty();
        unsafe { clone_ranges(ptr::from_ref(self).cast(), result.slot()) }
        result
    }
}

impl Drop for RangeStorage {
    fn drop(&mut self) {
        unsafe { drop_ranges(self.slot()) }
    }
}

// Shared borrows only read initialized records. A move transfers the whole
// allocation, and cloning gives each owner independent storage.
unsafe impl Send for RangeStorage {}
unsafe impl Sync for RangeStorage {}

unsafe extern "C" {
    #[link_name = "bootstrap.proof_range_storage::proof_range_record"]
    pub(crate) fn read_record(records: Borrowed, index: usize) -> Range;
    #[link_name = "bootstrap.proof_range_storage::proof_range_clone"]
    fn clone_ranges(storage: Borrowed, output: Slot);
    #[link_name = "bootstrap.proof_range_storage::proof_range_drop"]
    fn drop_ranges(storage: Slot);
    #[link_name = "bootstrap.proof_range_storage::range_set_full"]
    fn all(output: Slot);
}

type Borrowed = *const std::ffi::c_void;

type Append = unsafe extern "C" fn(Slot, *const u8, usize);

unsafe extern "C" {
    #[link_name = "bootstrap.contract_codec::numeric_write_ranges"]
    fn write_ranges(intervals: *const Range, count: usize, output: Slot, append: Append);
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

#[repr(C)]
pub(crate) struct ProofRanges {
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
    pub(crate) fn with_capacity(width: usize) -> Self {
        let mut output = Self::default();
        unsafe { reserve(&mut output, width) };
        output
    }

    pub(crate) fn repeated(range: &ScalarRanges, width: usize) -> Self {
        let mut output = Self::default();
        unsafe { repeat(&mut output, range, width) };
        output
    }

    pub(crate) fn resize_full(&mut self, width: usize) {
        unsafe { resize(self, width, true) };
    }

    pub(crate) fn resize_empty(&mut self, width: usize) {
        unsafe { resize(self, width, false) };
    }

    pub(crate) fn push(&mut self, value: ScalarRanges) {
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
