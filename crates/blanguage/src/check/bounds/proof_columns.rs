//! Typed borrows of the original proof facts held by Blink.
use super::Domains;
use crate::codec::{ReadStatus, contracts::{self, Native, Slot}};
use std::{ffi::c_void, mem::{ManuallyDrop, size_of}, ops::{Deref, DerefMut}, ptr, slice};

#[repr(u32)]
#[derive(Clone, Copy)]
pub(super) enum Kind { Nonzero, Domains }

// Each implementation matches the native layout and ownership of its kind.
pub(super) unsafe trait ProofColumnElement: Native + Send + Sync {
    const KIND: Kind;
}

unsafe impl ProofColumnElement for bool { const KIND: Kind = Kind::Nonzero; }
unsafe impl ProofColumnElement for Domains { const KIND: Kind = Kind::Domains; }

pub(super) type ProofNonzero = ProofColumn<bool>;
pub(super) type ProofDomains = ProofColumn<Domains>;

#[repr(C)]
pub(super) struct ProofColumn<T: ProofColumnElement> {
    rows: *mut T,
    count: usize,
    capacity: usize,
}

// Blink owns the allocation. Rust can only borrow initialized rows.
unsafe impl<T: ProofColumnElement> Send for ProofColumn<T> {}
unsafe impl<T: ProofColumnElement> Sync for ProofColumn<T> {}

unsafe extern "C" {
    #[link_name = "bootstrap.proof_columns::proof_column_reserve"]
    fn reserve(owner: Slot, width: usize, stride: usize);
    #[link_name = "bootstrap.proof_columns::proof_column_commit"]
    fn commit(owner: Slot, additional: usize);
    #[link_name = "bootstrap.proof_columns::proof_column_tail"]
    fn tail(owner: Slot, additional: usize, stride: usize) -> Slot;
    #[link_name = "bootstrap.proof_columns::proof_column_resize"]
    fn resize(owner: Slot, kind: Kind, width: usize) -> Slot;
    #[link_name = "bootstrap.proof_columns::proof_column_push"]
    fn push(owner: Slot, kind: Kind, source: Slot);
    #[link_name = "bootstrap.proof_columns::proof_column_copy"]
    fn copy(source: *const c_void, output: Slot, kind: Kind);
    #[link_name = "bootstrap.proof_columns::proof_column_repeat"]
    fn repeat(output: Slot, kind: Kind, source: *const c_void, width: usize);
    #[link_name = "bootstrap.proof_columns::proof_column_clear"]
    fn clear(owner: Slot, kind: Kind);
}

impl<T: ProofColumnElement> ProofColumn<T> {
    pub(super) fn with_capacity(width: usize) -> Self {
        let mut output = Self::default();
        unsafe { reserve(contracts::slot(&mut output), width, size_of::<T>()) };
        output
    }

    pub(super) fn repeated(value: &T, width: usize) -> Self {
        let mut output = Self::default();
        unsafe { repeat(contracts::slot(&mut output), T::KIND, contracts::address(value), width) };
        output
    }

    pub(super) fn resize_empty(&mut self, width: usize) {
        unsafe { resize(contracts::slot(self), T::KIND, width) };
    }

    pub(super) fn push(&mut self, value: T) {
        let mut moving = ManuallyDrop::new(value);
        unsafe { push(contracts::slot(self), T::KIND, contracts::slot(&mut *moving)) };
    }
}

impl ProofDomains {
    /// The writer must initialize all appended rows during the call.
    pub(super) unsafe fn append_output(&mut self, width: usize, write: impl FnOnce(*mut Domains)) {
        let rows = unsafe { tail(contracts::slot(self), width, size_of::<Domains>()) };
        write(rows.cast());
        // The native output binding initializes all rows during the call.
        unsafe { commit(contracts::slot(self), width) };
    }
}

impl<T: ProofColumnElement> Default for ProofColumn<T> {
    fn default() -> Self {
        Self { rows: ptr::null_mut(), count: 0, capacity: 0 }
    }
}

impl<T: ProofColumnElement> Clone for ProofColumn<T> {
    fn clone(&self) -> Self {
        let mut output = Self::default();
        unsafe { copy(contracts::address(self), contracts::slot(&mut output), T::KIND) };
        output
    }
}

impl<T: ProofColumnElement> Drop for ProofColumn<T> {
    fn drop(&mut self) {
        unsafe { clear(contracts::slot(self), T::KIND) };
    }
}

impl<T: ProofColumnElement> Deref for ProofColumn<T> {
    type Target = [T];

    fn deref(&self) -> &Self::Target {
        if self.count == 0 { return &[]; }
        unsafe { slice::from_raw_parts(self.rows, self.count) }
    }
}

impl<T: ProofColumnElement> DerefMut for ProofColumn<T> {
    fn deref_mut(&mut self) -> &mut Self::Target {
        if self.count == 0 { return &mut []; }
        unsafe { slice::from_raw_parts_mut(self.rows, self.count) }
    }
}

impl<T: ProofColumnElement + PartialEq> PartialEq for ProofColumn<T> {
    fn eq(&self, other: &Self) -> bool {
        self[..] == other[..]
    }
}

impl<T: ProofColumnElement> FromIterator<T> for ProofColumn<T> {
    fn from_iter<I: IntoIterator<Item = T>>(values: I) -> Self {
        let values = values.into_iter();
        let mut output = Self::with_capacity(values.size_hint().0);
        for value in values { output.push(value); }
        output
    }
}

impl<T: ProofColumnElement, const N: usize> From<[T; N]> for ProofColumn<T> {
    fn from(values: [T; N]) -> Self {
        values.into_iter().collect()
    }
}

impl<T: ProofColumnElement> Native for ProofColumn<T> {
    fn empty() -> Self { Self::default() }

    unsafe fn write(&self, output: Slot) {
        unsafe { contracts::write_slice(self, output) }
    }

    unsafe fn read(input: Slot, output: &mut Self) -> ReadStatus {
        unsafe { contracts::read_elements(input, &mut |value| output.push(value)) }
    }
}
