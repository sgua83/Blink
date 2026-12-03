//! Typed borrows of the original proof facts held by Blink.
use super::{Domains, address, view};
use crate::codec::{ReadStatus, contracts::{self, Native, Slot}};
use std::{ffi::c_void, mem::{ManuallyDrop, size_of}, ops::{Deref, DerefMut}, ptr, slice};

#[repr(u32)]
#[derive(Clone, Copy)]
pub(in crate::check) enum Kind { Nonzero, Domains }

// Each implementation matches the native layout and ownership of its kind.
pub(in crate::check) unsafe trait ProofColumnElement: Native + Default + Clone + Send + Sync {
    const NATIVE_KIND: Option<Kind> = None;
}

unsafe impl ProofColumnElement for bool { const NATIVE_KIND: Option<Kind> = Some(Kind::Nonzero); }
unsafe impl ProofColumnElement for Domains { const NATIVE_KIND: Option<Kind> = Some(Kind::Domains); }
unsafe impl ProofColumnElement for view::Borrow {}
unsafe impl ProofColumnElement for Option<address::Identity> {}

pub(super) type ProofNonzero = ProofColumn<bool>;
pub(super) type ProofDomains = ProofColumn<Domains>;
pub(super) type ProofViews = ProofColumn<view::Borrow>;
pub(in crate::check) type ProofAddresses = ProofColumn<Option<address::Identity>>;

#[repr(C)]
#[derive(Clone, Copy)]
pub(super) struct OwnedRows {
    stride: usize,
    empty: unsafe extern "C" fn(Slot),
    copy: unsafe extern "C" fn(*const c_void, Slot),
    drop: unsafe extern "C" fn(Slot),
}

impl OwnedRows {
    pub(super) const fn of<T: ProofColumnElement>() -> Self {
        unsafe extern "C" fn empty<T: Default>(slot: Slot) {
            unsafe { slot.cast::<T>().write(T::default()) };
        }
        unsafe extern "C" fn copy<T: Clone>(source: *const c_void, slot: Slot) {
            unsafe { slot.cast::<T>().write((&*source.cast::<T>()).clone()) };
        }
        unsafe extern "C" fn drop<T>(slot: Slot) {
            unsafe { slot.cast::<T>().drop_in_place() };
        }
        Self { stride: size_of::<T>(), empty: empty::<T>, copy: copy::<T>, drop: drop::<T> }
    }
}

#[repr(C)]
pub(in crate::check) struct ProofColumn<T: ProofColumnElement> {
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
    fn push(owner: Slot, source: *const c_void, stride: usize);
    #[link_name = "bootstrap.proof_columns::proof_column_copy"]
    fn copy(source: *const c_void, output: Slot, kind: Kind);
    #[link_name = "bootstrap.proof_columns::proof_column_repeat"]
    fn repeat(output: Slot, kind: Kind, source: *const c_void, width: usize);
    #[link_name = "bootstrap.proof_columns::proof_column_clear"]
    fn clear(owner: Slot, kind: Kind);
    #[link_name = "bootstrap.proof_columns::proof_owned_column_resize"]
    fn resize_owned(owner: Slot, width: usize, rows: OwnedRows);
    #[link_name = "bootstrap.proof_columns::proof_owned_column_copy"]
    fn copy_owned(source: *const c_void, output: Slot, rows: OwnedRows);
    #[link_name = "bootstrap.proof_columns::proof_owned_column_repeat"]
    fn repeat_owned(output: Slot, source: *const c_void, width: usize, rows: OwnedRows);
    #[link_name = "bootstrap.proof_columns::proof_owned_column_clear"]
    fn clear_owned(owner: Slot, rows: OwnedRows);
}

impl<T: ProofColumnElement> ProofColumn<T> {
    pub(in crate::check) fn with_capacity(width: usize) -> Self {
        let mut output = Self::default();
        output.reserve(width);
        output
    }

    pub(in crate::check) fn reserve(&mut self, width: usize) {
        unsafe { reserve(contracts::slot(self), width, size_of::<T>()) };
    }

    pub(super) fn repeated(value: &T, width: usize) -> Self {
        let mut output = Self::default();
        let target = contracts::slot(&mut output);
        let source = contracts::address(value);
        unsafe {
            match T::NATIVE_KIND {
                Some(kind) => repeat(target, kind, source, width),
                None => repeat_owned(target, source, width, OwnedRows::of::<T>()),
            }
        };
        output
    }

    pub(super) fn resize_empty(&mut self, width: usize) {
        let owner = contracts::slot(self);
        unsafe {
            match T::NATIVE_KIND {
                Some(kind) => { resize(owner, kind, width); }
                None => resize_owned(owner, width, OwnedRows::of::<T>()),
            }
        };
    }

    pub(in crate::check) fn push(&mut self, value: T) {
        let moving = ManuallyDrop::new(value);
        unsafe { push(contracts::slot(self), contracts::address(&*moving), size_of::<T>()) };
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
        let source = contracts::address(self);
        let target = contracts::slot(&mut output);
        unsafe {
            match T::NATIVE_KIND {
                Some(kind) => copy(source, target, kind),
                None => copy_owned(source, target, OwnedRows::of::<T>()),
            }
        };
        output
    }
}

impl<T: ProofColumnElement> Drop for ProofColumn<T> {
    fn drop(&mut self) {
        let owner = contracts::slot(self);
        unsafe {
            match T::NATIVE_KIND {
                Some(kind) => clear(owner, kind),
                None => clear_owned(owner, OwnedRows::of::<T>()),
            }
        };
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
