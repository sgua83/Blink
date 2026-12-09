//! Rust callers borrow the same C-layout keys compared by the B fact store.
use crate::{
    codec::{ReadStatus, contracts::{self, Address, Bytes, Native, Slot, address, append, slot}},
    ir::{Bits, Comparison, Reg, Scalar},
};
use std::{cmp::Ordering, ffi::c_void, ptr};

pub(crate) mod origins {
    use super::{ValueIdentity, clear_tree};
    use crate::ir::Reg;
    use crate::codec::{ReadStatus, contracts::{self, Bytes, Native, Slot}};
    use std::{cmp::Ordering, ffi::c_void, mem::ManuallyDrop, ops::{Deref, DerefMut}, ptr, slice};

    /// The native list preserves source order, including the primary origin and repetitions.
    #[repr(C)]
    pub(crate) struct OriginList {
        records: *mut ValueIdentity,
        root: usize,
        count: usize,
        capacity: usize,
    }

    /// Each initialized row owns its B origin list. Moving a row transfers that allocation.
    #[repr(C)]
    pub(crate) struct OriginRows {
        records: *mut OriginList,
        root: usize,
        count: usize,
        capacity: usize,
    }

    unsafe impl Send for OriginList {}
    unsafe impl Sync for OriginList {}
    unsafe impl Send for OriginRows {}
    unsafe impl Sync for OriginRows {}

    type Append = unsafe extern "C" fn(Slot, *const u8, usize);

    #[repr(C)]
    struct OriginStorageView { records: *mut c_void, count: usize }

    unsafe extern "C" {
        #[link_name = "bootstrap.proof_origins::origin_storage_view"]
        fn view(owner: *const c_void) -> OriginStorageView;
        #[link_name = "bootstrap.proof_origins::origin_list_compare"]
        fn compare_list(left: &OriginList, right: &OriginList) -> i32;
        #[link_name = "bootstrap.proof_origins::origin_rows_equal"]
        fn equal_rows(left: &OriginRows, right: &OriginRows) -> bool;
        #[link_name = "bootstrap.proof_origins::origin_list_get"]
        fn get_value(list: &OriginList, index: usize) -> *const ValueIdentity;
        #[link_name = "bootstrap.proof_origins::origin_list_append"]
        fn append_list(list: &mut OriginList, values: *const ValueIdentity, count: usize);
        #[link_name = "bootstrap.proof_origins::origin_list_copy"]
        fn copy_list(source: &OriginList, output: &mut OriginList);
        #[link_name = "bootstrap.proof_origins::origin_list_promote"]
        fn promote(list: &mut OriginList, identity: &ValueIdentity);
        #[link_name = "bootstrap.proof_origins::origin_rows_push"]
        fn push_row(rows: &mut OriginRows, list: &mut OriginList);
        #[link_name = "bootstrap.proof_origins::origin_rows_bind_registers"]
        fn bind_registers(owner: &mut OriginRows, registers: *const Reg, width: usize,
                          register_count: usize, order: RegisterOriginOrder);
        #[link_name = "bootstrap.proof_origins::origin_rows_resize"]
        fn resize_rows(rows: &mut OriginRows, length: usize);
        #[link_name = "bootstrap.proof_origins::origin_rows_copy"]
        fn copy_rows(source: &OriginRows, output: &mut OriginRows);
        #[link_name = "bootstrap.proof_origins::origin_rows_clear"]
        fn clear_rows(rows: &mut OriginRows);

        #[link_name = "bootstrap.contract_codec::write_origin_list"]
        fn write_list(list: &OriginList, output: Slot, append: Append);
        #[link_name = "bootstrap.contract_codec::read_origin_list"]
        fn read_list(input: Bytes, position: *mut usize, list: &mut OriginList) -> ReadStatus;
        #[link_name = "bootstrap.contract_codec::write_origin_rows"]
        fn write_rows(rows: &OriginRows, output: Slot, append: Append);
        #[link_name = "bootstrap.contract_codec::read_origin_rows"]
        fn read_rows(input: Bytes, position: *mut usize, rows: &mut OriginRows) -> ReadStatus;
    }

    impl OriginList {
        pub(crate) const fn new() -> Self {
            Self { records: ptr::null_mut(), root: 0, count: 0, capacity: 0 }
        }

        pub(crate) fn as_slice(&self) -> &[ValueIdentity] { self }

        pub(crate) fn push(&mut self, value: ValueIdentity) {
            unsafe { append_list(self, &value, 1) }
        }

        pub(crate) fn promote(&mut self, identity: ValueIdentity) {
            unsafe { promote(self, &identity); }
        }

    }

    #[repr(u32)]
    pub(crate) enum RegisterOriginOrder { Preserve, Primary }

    impl OriginRows {
        pub(crate) fn bind_registers(&mut self, registers: &[Reg], width: usize, order: RegisterOriginOrder) {
            unsafe { bind_registers(self, registers.as_ptr(), width, registers.len(), order); }
        }

        pub(crate) const fn new() -> Self {
            Self { records: ptr::null_mut(), root: 0, count: 0, capacity: 0 }
        }

        pub(crate) fn resize(&mut self, length: usize) {
            unsafe { resize_rows(self, length) }
        }

        pub(crate) fn push(&mut self, list: OriginList) {
            let mut moving = ManuallyDrop::new(list);
            unsafe { push_row(self, &mut moving); }
        }
    }

    macro_rules! owned_sequence {
        ($table:ty, $element:ty, $copy:ident, $drop:expr, $write:ident, $read:ident, $equal:expr) => {
            impl Default for $table {
                fn default() -> Self { Self::new() }
            }
            impl Clone for $table {
                fn clone(&self) -> Self {
                    let mut output = Self::new();
                    unsafe { $copy(self, &mut output); }
                    output
                }
            }
            impl Drop for $table {
                fn drop(&mut self) { ($drop)(self) }
            }
            impl Deref for $table {
                type Target = [$element];
                fn deref(&self) -> &Self::Target {
                    let storage = unsafe { view(ptr::from_ref(self).cast()) };
                    if storage.count == 0 { return &[]; }
                    unsafe { slice::from_raw_parts(storage.records.cast(), storage.count) }
                }
            }
            impl DerefMut for $table {
                fn deref_mut(&mut self) -> &mut Self::Target {
                    let storage = unsafe { view(ptr::from_mut(self).cast()) };
                    if storage.count == 0 { return &mut []; }
                    unsafe { slice::from_raw_parts_mut(storage.records.cast(), storage.count) }
                }
            }
            impl PartialEq for $table {
                fn eq(&self, other: &Self) -> bool { ($equal)(self, other) }
            }
            impl Eq for $table {}
            impl Extend<$element> for $table {
                fn extend<I: IntoIterator<Item = $element>>(&mut self, values: I) {
                    for value in values { self.push(value); }
                }
            }
            impl FromIterator<$element> for $table {
                fn from_iter<I: IntoIterator<Item = $element>>(values: I) -> Self {
                    let mut result = Self::new();
                    result.extend(values);
                    result
                }
            }
            impl<const N: usize> From<[$element; N]> for $table {
                fn from(values: [$element; N]) -> Self { values.into_iter().collect() }
            }
            impl<'a> IntoIterator for &'a $table {
                type Item = &'a $element;
                type IntoIter = slice::Iter<'a, $element>;
                fn into_iter(self) -> Self::IntoIter { self.iter() }
            }
            impl<'a> IntoIterator for &'a mut $table {
                type Item = &'a mut $element;
                type IntoIter = slice::IterMut<'a, $element>;
                fn into_iter(self) -> Self::IntoIter { self.iter_mut() }
            }
            impl Native for $table {
                fn empty() -> Self { Self::new() }
                unsafe fn write(&self, output: Slot) {
                    unsafe { $write(self, output, contracts::append) }
                }
                unsafe fn read(input: Slot, output: &mut Self) -> ReadStatus {
                    let (bytes, position) = unsafe { contracts::input(input) };
                    unsafe { $read(bytes, position, output) }
                }
            }
        };
    }

    owned_sequence!(OriginList, ValueIdentity, copy_list, |list: &mut OriginList| unsafe {
        clear_tree(contracts::slot(list));
    }, write_list, read_list, |left, right| unsafe { compare_list(left, right) == 0 });

    impl Ord for OriginList {
        fn cmp(&self, other: &Self) -> Ordering { unsafe { compare_list(self, other).cmp(&0) } }
    }

    impl PartialOrd for OriginList {
        fn partial_cmp(&self, other: &Self) -> Option<Ordering> { Some(self.cmp(other)) }
    }
    owned_sequence!(OriginRows, OriginList, copy_rows, |rows: &mut OriginRows| unsafe {
        clear_rows(rows);
    }, write_rows, read_rows, |left, right| unsafe { equal_rows(left, right) });

    pub(crate) struct OriginValues {
        list: OriginList,
        index: usize,
    }
    impl Iterator for OriginValues {
        type Item = ValueIdentity;
        fn next(&mut self) -> Option<Self::Item> {
            let value = unsafe { get_value(&self.list, self.index).as_ref() }.copied()?;
            self.index += 1;
            Some(value)
        }
    }
    impl IntoIterator for OriginList {
        type Item = ValueIdentity;
        type IntoIter = OriginValues;
        fn into_iter(self) -> Self::IntoIter { OriginValues { list: self, index: 0 } }
    }
}
pub(crate) mod ranges {
    //! Typed access to the initialized rows of the Blink-owned proof range column.
    use crate::ir::scalar_ranges::{BitRange as Range, Pair};
    use crate::codec::{ReadStatus, contracts::{self, Bytes, Native, Slot, append}};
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

    /// Native storage. Blink produces the borrowed view of its initialized records.
    #[repr(C)]
    pub(crate) struct RangeStorage([u64; 3]);

    #[repr(C)]
    struct RangeSpan<T> {
        rows: *mut T,
        count: usize,
    }

    impl RangeStorage {
        pub(crate) fn empty() -> Self {
            Self([0; 3])
        }

        pub(crate) fn as_slice(&self) -> &[Range] {
            let span = unsafe { range_span(self) };
            unsafe { slice::from_raw_parts(span.rows, span.count) }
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
        #[link_name = "bootstrap.proof_range_storage::proof_range_span"]
        fn range_span(storage: &RangeStorage) -> RangeSpan<Range>;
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
        #[link_name = "bootstrap.element_proofs::contract_write_proof_range"]
        fn write_range(storage: &RangeStorage, output: Slot, append: Append);
        #[link_name = "bootstrap.contract_codec::numeric_read_ranges"]
        fn read_ranges(input: Bytes, position: *mut usize, output: Slot) -> ReadStatus;
    }

    impl Native for ScalarRanges {
        fn empty() -> Self {
            Self::empty()
        }

        unsafe fn write(&self, output: Slot) {
            unsafe { write_range(&self.0, output, append) }
        }

        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            let (bytes, position) = unsafe { contracts::input(context) };
            unsafe { read_ranges(bytes, position, output.0.slot()) }
        }
    }
    contracts::codec!(ScalarRanges);

    #[derive(Default)]
    #[repr(C)]
    pub(crate) struct ProofRanges([usize; 3]);
    // Blink exclusively owns the allocation. Slice borrows cover initialized rows.
    unsafe impl Send for ProofRanges {}
    unsafe impl Sync for ProofRanges {}

    unsafe extern "C" {
        #[link_name = "bootstrap.proof_ranges::proof_range_column_span"]
        fn column_span(owner: *const ProofRanges) -> RangeSpan<ScalarRanges>;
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
            let span = unsafe { column_span(self) };
            unsafe { slice::from_raw_parts(span.rows, span.count) }
        }
    }

    impl DerefMut for ProofRanges {
        fn deref_mut(&mut self) -> &mut Self::Target {
            let span = unsafe { column_span(ptr::from_mut(self)) };
            unsafe { slice::from_raw_parts_mut(span.rows, span.count) }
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
}
#[path = "facts.rs"]
pub(crate) mod tree;
#[path = "codec.rs"]
pub(crate) mod conditions;
pub(crate) mod columns {
    use crate::codec::{ReadStatus, contracts::{self, Native, Slot}};
    use crate::compiled_facts::{
        conditions::{self, ConditionSlots},
        domains::Domains,
        origins::OriginRows,
        ranges::ProofRanges,
    };
    use std::{ffi::c_void, mem::{ManuallyDrop, size_of}, ops::{Deref, DerefMut}, ptr, slice};

    #[repr(u32)]
    #[derive(Clone, Copy)]
    pub(crate) enum Kind { Nonzero, Domains }

    // Each implementation matches the native layout and ownership of its kind.
    pub(crate) unsafe trait ProofColumnElement: Native + Default + Clone + Send + Sync {
        const NATIVE_KIND: Option<Kind> = None;
    }

    unsafe impl ProofColumnElement for bool {
        const NATIVE_KIND: Option<Kind> = Some(Kind::Nonzero);
    }

    pub(crate) type ProofNonzero = ProofColumn<bool>;

    #[repr(C)]
    #[derive(Clone, Copy)]
    pub(crate) struct OwnedRows {
        stride: usize,
        empty: unsafe extern "C" fn(Slot),
        copy: unsafe extern "C" fn(*const c_void, Slot),
        drop: unsafe extern "C" fn(Slot),
    }

    impl OwnedRows {
        pub(crate) const fn of<T: ProofColumnElement>() -> Self {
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
    pub(crate) struct ProofColumn<T: ProofColumnElement> {
        rows: *mut T,
        count: usize,
        capacity: usize,
    }

    #[derive(Clone, Copy)]
    #[repr(C)]
    pub(crate) struct ProofFieldHost {
        views: OwnedRows,
        addresses: OwnedRows,
    }

    impl ProofFieldHost {
        pub(crate) const fn of<View: ProofColumnElement, OptionalAddress: ProofColumnElement>() -> Self {
            Self { views: OwnedRows::of::<View>(), addresses: OwnedRows::of::<OptionalAddress>() }
        }
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.element_proofs::copy_proof_fields"]
        fn copy_proof_fields(output: Slot, source: *const c_void, host: ProofFieldHost);
    }

    impl<View: ProofColumnElement, OptionalAddress: ProofColumnElement> Clone for ProofRecord<View, OptionalAddress> {
        fn clone(&self) -> Self {
            let mut output = Self::default();
            unsafe {
                copy_proof_fields(contracts::slot(&mut output), contracts::address(self), ProofFieldHost::of::<View, OptionalAddress>());
            }
            output
        }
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
        pub(crate) fn with_capacity(width: usize) -> Self {
            let mut output = Self::default();
            output.reserve(width);
            output
        }

        pub(crate) fn reserve(&mut self, width: usize) {
            unsafe { reserve(contracts::slot(self), width, size_of::<T>()) };
        }

        pub(crate) fn repeated(value: &T, width: usize) -> Self {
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

        pub(crate) fn resize_empty(&mut self, width: usize) {
            let owner = contracts::slot(self);
            unsafe {
                match T::NATIVE_KIND {
                    Some(kind) => { resize(owner, kind, width); }
                    None => resize_owned(owner, width, OwnedRows::of::<T>()),
                }
            };
        }

        pub(crate) fn push(&mut self, value: T) {
            let moving = ManuallyDrop::new(value);
            unsafe { push(contracts::slot(self), contracts::address(&*moving), size_of::<T>()) };
        }

        /// The writer must initialize all appended rows during the call.
        pub(crate) unsafe fn append_output(&mut self, width: usize, write: impl FnOnce(*mut T)) {
            let rows = unsafe { tail(contracts::slot(self), width, size_of::<T>()) };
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

    unsafe impl ProofColumnElement for Domains { const NATIVE_KIND: Option<Kind> = Some(Kind::Domains); }

    pub(crate) type ProofDomains = ProofColumn<Domains>;

    unsafe impl<Storage> ProofColumnElement for Option<Identity<Storage>>
    where Storage: ProofView + crate::codec::contracts::addresses::PublicAddressStorage {}

    pub(crate) trait ProofView: ProofColumnElement {
        fn has_compiled_sources(&self) -> bool;
    }

    #[derive(Default)]
    #[repr(C)]
    pub(crate) struct ProofRecord<View: ProofColumnElement, OptionalAddress: ProofColumnElement> {
        // 首项是实际来源，其余是当前路径已经证明相等的快照。
        pub(crate) origins: OriginRows,
        pub(crate) conditions: ConditionSlots,
        // 标量按数值次序编码；整数符号偏置和可逆浮点有序位复用同一区间集合。
        pub(crate) ranges: ProofRanges,
        pub(crate) nonzero: ProofNonzero,
        pub(crate) domains: ProofDomains,
        // view分量的实际借用来源，与数值事实分别合流；只存在于编译期。
        pub(crate) views: ProofColumn<View>,
        // Address bits describe storage numerically; they grant no borrow or lifetime.
        pub(crate) addresses: ProofColumn<OptionalAddress>,
    }

    impl<View: ProofView, Address> crate::codec::Encode for ProofRecord<View, Option<Address>>
    where Option<Address>: ProofColumnElement {
        fn encode(&self, writer: &mut crate::codec::Writer) {
            contracts::encode(self, writer);
        }
    }

    impl<View: ProofView, Address> crate::codec::Decode for ProofRecord<View, Option<Address>>
    where Option<Address>: ProofColumnElement {
        fn decode(reader: &mut crate::codec::Reader<'_>) -> crate::codec::Result<Self> {
            contracts::decode(reader)
        }
    }

    const _: () = {
        use crate::codec::contracts::{
            self, Address, Bytes, Read as ReadCallback, Write as WriteCallback,
        };

        #[repr(C)]
        struct Writer {
            views: WriteCallback,
            addresses: WriteCallback,
        }

        #[repr(C)]
        struct Reader {
            views: ReadCallback,
            addresses: ReadCallback,
        }

        unsafe extern "C" {
            #[link_name = "bootstrap.element_proofs::contract_write_proof"]
            fn write(output: Slot, proof: Address, host: Writer, append: unsafe extern "C" fn(Slot, *const u8, usize));
            #[link_name = "bootstrap.element_proofs::contract_read_proof"]
            fn read(input: Bytes, position: *mut usize, context: Slot, proof: Slot, host: Reader,
                invalid_reference: unsafe extern "C" fn(Slot) -> ReadStatus) -> ReadStatus;
        }

        unsafe extern "C" fn empty_view<View: ProofView>(source: Address) -> u32 {
            u32::from(!unsafe { &*source.cast::<View>() }.has_compiled_sources())
        }

        unsafe extern "C" fn empty_address<Address>(source: crate::codec::contracts::Address) -> u32 {
            u32::from(unsafe { &*source.cast::<Option<Address>>() }.is_none())
        }

        unsafe extern "C" fn write_views<View: ProofView>(source: Address, output: Slot) {
            unsafe { contracts::write_trimmed(&*source.cast::<ProofColumn<View>>(), output, empty_view::<View>) }
        }

        unsafe extern "C" fn write_addresses<Address>(source: crate::codec::contracts::Address, output: Slot)
        where Option<Address>: ProofColumnElement {
            unsafe {
                contracts::write_trimmed(&*source.cast::<ProofColumn<Option<Address>>>(), output, empty_address::<Address>)
            }
        }

        impl<View: ProofView, Address> Native for ProofRecord<View, Option<Address>>
        where Option<Address>: ProofColumnElement {
            fn empty() -> Self {
                Self::default()
            }

            unsafe fn write(&self, output: Slot) {
                let host = Writer { views: write_views::<View>, addresses: write_addresses::<Address> };
                unsafe { write(output, contracts::address(self), host, contracts::append) };
            }

            unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                let mut proof = Self::default();
                let (bytes, position) = unsafe { contracts::input(context) };
                let host = Reader {
                    views: contracts::read_value::<ProofColumn<View>>,
                    addresses: contracts::read_value::<ProofColumn<Option<Address>>>,
                };
                let status = unsafe {
                    read(bytes, position, context, contracts::slot(&mut proof), host, conditions::invalid_reference)
                };
                if status == ReadStatus::Success {
                    *output = proof;
                }
                status
            }
        }
    };

    use crate::{
        codec::contracts::{NormalizeContract, addresses::{Identity, Origin}},
        compiled_facts::{conditions::Clause, contract::Normalizer},
    };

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

    unsafe extern "C" fn normalize_borrow_field<B: NormalizeContract>(normal: *mut Normalizer, borrow: *mut c_void) {
        unsafe { &mut *borrow.cast::<B>() }.normalize_contract(unsafe { &mut *normal });
    }

    unsafe extern "C" fn address_storage_borrow<B>(slot: *mut c_void) -> *mut c_void {
        match unsafe { &mut *slot.cast::<Option<Identity<B>>>() } {
            Some(Identity::Storage(borrow)) => ptr::from_mut(borrow).cast(),
            _ => ptr::null_mut(),
        }
    }

    impl Normalizer {
        pub(crate) fn proof<B: ProofView + NormalizeContract>(&mut self, proof: &mut ProofRecord<B, Option<Identity<B>>>)
        where Option<Identity<B>>: ProofColumnElement {
            let host = ProofContractHost {
                clause: Self::normalize_borrowed_clause,
                borrow: normalize_borrow_field::<B>,
                storage: address_storage_borrow::<B>,
            };
            unsafe {
                normalize_public_proof(
                    &mut proof.conditions, ProofBorrowSpan::of(&mut proof.views),
                    ProofBorrowSpan::of(&mut proof.addresses), self, host,
                )
            };
        }
    }

    impl<View, OptionalAddress> PartialEq for ProofRecord<View, OptionalAddress>
    where
        View: ProofColumnElement + PartialEq,
        OptionalAddress: ProofColumnElement + PartialEq,
    {
        fn eq(&self,other:&Self)->bool {
            // The existing Condition equality owns canonical node identity.
            self.origins==other.origins && self.conditions==other.conditions
                && self.ranges.iter().map(|range|&range.0).eq(other.ranges.iter().map(|range|&range.0))
                && self.nonzero==other.nonzero && self.domains==other.domains
                && self.views==other.views && self.addresses==other.addresses
        }
    }
    impl<View, OptionalAddress> Eq for ProofRecord<View, OptionalAddress>
    where
        View: ProofColumnElement + Eq,
        OptionalAddress: ProofColumnElement + Eq,
    {}

    impl<B: ProofView + NormalizeContract> NormalizeContract for ProofRecord<B, Option<Identity<B>>>
    where Option<Identity<B>>: ProofColumnElement {
        fn normalize_contract(&mut self, normal: &mut Normalizer) {
            normal.proof(self);
        }
    }

    impl Normalizer {
        pub(crate) fn origin<B: NormalizeContract, P>(&mut self, origin: &mut Origin<B, P>) {
            origin.normalize_contract(self);
        }
    }
}
#[path = "contract.rs"]
pub(crate) mod contract;

pub(crate) mod fact_projections {
    use super::{Fact, IndexDomain, Operand, ScalarPredicate, ValueIdentity};
    use crate::ir::{Comparison, Scalar};
    use std::{ffi::c_void, mem::MaybeUninit, ptr};

    type Borrowed = *const c_void;
    type Slot = *mut c_void;

    #[derive(Clone, Copy, Default)]
    #[repr(C)]
    pub(crate) struct Fields {
        present: u32,
        kind: u32,
        first: Borrowed,
        second: Borrowed,
        payload: Borrowed,
        scalar: Borrowed,
        value: u64,
        mask: u64,
        flag: u32,
        fixed: u32,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.fact_key::inspect_fact"]
        fn project(fact: Borrowed) -> Fields;
        #[link_name = "bootstrap.fact_key::materialize_fact"]
        fn materialize(view: Fields, output: Slot);
        #[link_name = "bootstrap.fact_key::fact_bound"]
        fn fact_bound(identity: Borrowed, scalar: Borrowed, value: u64, minimum: u32) -> Fields;
        #[link_name = "bootstrap.fact_key::inspect_fact_scalar"]
        pub(crate) fn scalar(value: Borrowed) -> ScalarView;
    }

    impl From<&Fact> for Fields {
        fn from(fact: &Fact) -> Self {
            unsafe { project(ptr::from_ref(fact).cast()) }
        }
    }

    pub(crate) unsafe fn key(view: Fields) -> Fact {
        let mut result = std::mem::MaybeUninit::<Fact>::uninit();
        unsafe {
            materialize(view, result.as_mut_ptr().cast());
            result.assume_init()
        }
    }

    type Lookup = unsafe extern "C" fn(Slot, &ValueIdentity) -> *const ValueIdentity;

    unsafe extern "C" {
        #[link_name = "bootstrap.fact_key::rename_fact_key"]
        fn rename_key(source: &Fact, output: *mut Fact, context: Slot, lookup: Lookup);
        #[link_name = "bootstrap.fact_key::rename_index_domain"]
        fn rename_domain(source: &IndexDomain, output: *mut IndexDomain, context: Slot, lookup: Lookup) -> *const IndexDomain;
        #[link_name = "bootstrap.fact_key::visit_domain_identities"]
        fn visit_domain_identities(source: &IndexDomain, context: Borrowed,
            accept: unsafe extern "C" fn(Borrowed, &ValueIdentity) -> u32) -> u32;
    }

    struct IdentityMapping<'a, F> {
        map: &'a F,
        mapped: MaybeUninit<ValueIdentity>,
    }

    unsafe extern "C" fn mapped_identity<F: Fn(ValueIdentity) -> ValueIdentity>(
        context: Slot, source: &ValueIdentity,
    ) -> *const ValueIdentity {
        let mapping = unsafe { &mut *context.cast::<IdentityMapping<'_, F>>() };
        let result = (mapping.map)(*source);
        if result == *source {
            return ptr::null();
        }
        // B copies this value before it asks for the next identity.
        mapping.mapped.write(result)
    }

    pub(crate) fn map_fact<F: Fn(ValueIdentity) -> ValueIdentity>(source: Fact, map: &F) -> Fact {
        let mut mapping = IdentityMapping { map, mapped: MaybeUninit::uninit() };
        let mut output = MaybeUninit::uninit();
        unsafe {
            rename_key(&source, output.as_mut_ptr(), ptr::from_mut(&mut mapping).cast(), mapped_identity::<F>);
            output.assume_init()
        }
    }

    pub(crate) fn map_domain<F: Fn(ValueIdentity) -> ValueIdentity>(source: IndexDomain, map: &F) -> IndexDomain {
        let mut mapping = IdentityMapping { map, mapped: MaybeUninit::uninit() };
        let mut output = MaybeUninit::uninit();
        // The result borrows either the original record or this call's output.
        unsafe {
            *rename_domain(&source, output.as_mut_ptr(), ptr::from_mut(&mut mapping).cast(), mapped_identity::<F>)
        }
    }

    pub(crate) fn any_domain_identity<F: Fn(&ValueIdentity) -> bool>(domain: &IndexDomain, test: &F) -> bool {
        unsafe extern "C" fn matches<F: Fn(&ValueIdentity) -> bool>(context: Borrowed, identity: &ValueIdentity) -> u32 {
            let test = unsafe { &*context.cast::<F>() };
            u32::from(test(identity))
        }
        unsafe { visit_domain_identities(domain, ptr::from_ref(test).cast(), matches::<F>) != 0 }
    }

    pub(crate) use crate::compiled_facts::order_identity as compare;

    #[repr(C)]
    pub(crate) struct ScalarView {
        kind: u32,
        width: u32,
        mask: u64,
        bias: u64,
    }
    pub(crate) unsafe extern "C" fn same_scalar(a: Borrowed, b: Borrowed) -> u32 {
        u32::from(unsafe { *a.cast::<Scalar>() == *b.cast::<Scalar>() })
    }

    pub(crate) fn bound(id: &ValueIdentity, scalar: &Scalar, value: u64, minimum: bool) -> Fields {
        unsafe { fact_bound(ptr::from_ref(id).cast(), ptr::from_ref(scalar).cast(), value, u32::from(minimum)) }
    }

    #[derive(Default)]
    #[repr(C)]
    pub(crate) struct OperandView {
        identity: Borrowed,
        bits: u64,
        scalar: Borrowed,
        is_constant: u32,
    }
    pub(crate) fn operand(value: &Operand) -> OperandView {
        match value {
            Operand::Value(id) => OperandView {
                identity: ptr::from_ref(id).cast(),
                bits: 0,
                scalar: ptr::null(),
                is_constant: 0,
            },
            Operand::Constant(scalar, bits) => OperandView {
                identity: ptr::null(),
                bits: *bits,
                scalar: ptr::from_ref(scalar).cast(),
                is_constant: 1,
            },
        }
    }
    // The comparison subset of bootstrap.scalar_fold::BinaryOperation.
    #[repr(u32)]
    enum PredicateOperation {
        Equal = 10,
        NotEqual = 11,
        Less = 12,
        Greater = 13,
        LessEqual = 14,
        GreaterEqual = 15,
    }
    #[repr(C)]
    pub(crate) struct PredicateView {
        scalar: Borrowed,
        operation: PredicateOperation,
        left: OperandView,
        right: OperandView,
    }
    impl PredicateView {
        pub(crate) unsafe fn key(self) -> ScalarPredicate {
            let operation = match self.operation {
                PredicateOperation::Equal => Comparison::Equal,
                PredicateOperation::NotEqual => Comparison::NotEqual,
                PredicateOperation::Less => Comparison::Less,
                PredicateOperation::Greater => Comparison::Greater,
                PredicateOperation::LessEqual => Comparison::LessEqual,
                PredicateOperation::GreaterEqual => Comparison::GreaterEqual,
            };
            let scalar = unsafe { *self.scalar.cast::<Scalar>() };
            ScalarPredicate::new(operation, scalar, unsafe { operand_key(self.left) }, unsafe { operand_key(self.right) })
        }
    }
    pub(crate) unsafe extern "C" fn predicate(value: Borrowed) -> PredicateView {
        let value = unsafe { &*value.cast::<ScalarPredicate>() };
        let operation = match value.op {
            Comparison::Equal => PredicateOperation::Equal,
            Comparison::NotEqual => PredicateOperation::NotEqual,
            Comparison::Less => PredicateOperation::Less,
            Comparison::Greater => PredicateOperation::Greater,
            Comparison::LessEqual => PredicateOperation::LessEqual,
            Comparison::GreaterEqual => PredicateOperation::GreaterEqual,
        };
        PredicateView {
            scalar: ptr::from_ref(&value.scalar).cast(),
            operation,
            left: operand(&value.a),
            right: operand(&value.b),
        }
    }

    #[repr(C)]
    pub(crate) struct DomainView {
        kind: u32,
        identity: Borrowed,
        count: u32,
        distance: u32,
    }
    pub(crate) unsafe extern "C" fn domain(value: Borrowed) -> DomainView {
        let mut view = DomainView {
            kind: 0,
            identity: ptr::null(),
            count: 0,
            distance: 0,
        };
        match unsafe { &*value.cast::<IndexDomain>() } {
            IndexDomain::Fixed(count) => {
                view.kind = 1;
                view.count = *count;
            }
            IndexDomain::Upper(id, distance) => {
                view.kind = 2;
                view.identity = ptr::from_ref(id).cast();
                view.distance = *distance;
            }
            IndexDomain::ApplicationData(id) => {
                view.kind = 3;
                view.identity = ptr::from_ref(id).cast();
            }
            IndexDomain::ApplicationLength(id) => {
                view.kind = 4;
                view.identity = ptr::from_ref(id).cast();
            }
            _ => {}
        }
        view
    }

    pub(crate) unsafe fn operand_key(view: OperandView) -> Operand {
        if view.is_constant != 0 {
            Operand::Constant(unsafe { *view.scalar.cast::<Scalar>() }, view.bits)
        } else {
            Operand::Value(unsafe { *view.identity.cast::<ValueIdentity>() })
        }
    }
    #[derive(Default)]
    #[repr(C)]
    pub(crate) struct ExpressionView {
        present: u32,
        operation: u32,
        scalar: Borrowed,
        left: OperandView,
        right: OperandView,
        definition: Borrowed,
    }
    pub(crate) fn expression(value: &super::IntegerExpression) -> ExpressionView {
        use super::{IntegerExpression, IntegerOperation};
        let IntegerExpression::Binary(op, scalar, left, right) = value else {
            return ExpressionView {
                present: 1,
                operation: 10,
                scalar: ptr::from_ref(&Scalar::U32).cast(),
                definition: ptr::from_ref(value).cast(),
                ..Default::default()
            };
        };
        let operation = match op {
            IntegerOperation::Add => 0,
            IntegerOperation::Subtract => 1,
            IntegerOperation::Multiply => 2,
            IntegerOperation::Divide => 3,
            IntegerOperation::Remainder => 4,
            IntegerOperation::And => 5,
            IntegerOperation::Or => 6,
            IntegerOperation::Xor => 7,
            IntegerOperation::ShiftLeft => 8,
            IntegerOperation::ShiftRight => 9,
        };
        ExpressionView {
            present: 1,
            operation,
            scalar: ptr::from_ref(scalar).cast(),
            left: operand(left),
            right: operand(right),
            definition: ptr::from_ref(value).cast(),
        }
    }
    // Both value and comparison conditions borrow this same original domain field.
    #[derive(Default)]
    #[repr(C)]
    pub(crate) struct ConditionDomain {present:u32,common:u32,original:Borrowed}
    impl From<&IndexDomain> for ConditionDomain {
        fn from(domain:&IndexDomain)->Self {
            Self{present:1,common:u32::from(matches!(domain,IndexDomain::CommonRange(..))),original:ptr::from_ref(domain).cast()}
        }
    }
}

impl ScalarPredicate {
    pub(crate) fn new(mut op: Comparison, scalar: Scalar, mut a: Operand, mut b: Operand) -> Self {
        match op {
            Comparison::Greater => { op = Comparison::Less; std::mem::swap(&mut a, &mut b); }
            Comparison::GreaterEqual => { op = Comparison::LessEqual; std::mem::swap(&mut a, &mut b); }
            Comparison::Equal | Comparison::NotEqual if b < a => std::mem::swap(&mut a, &mut b),
            _ => {}
        }
        Self { op, scalar, a, b }
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.ordered_tree::fact_tree_clear"]
    pub(crate) fn clear_tree(tree: Slot);
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u32)]
pub(crate) enum ValueIdentity {
    Register(Reg),
    // 资源的长度身份不随每次装载而变化；只存在于编译期。
    DataLength(usize),
    TileLength,
    // 原生位置参数入口的内容身份，与传递地址的机器寄存器分开。
    ParameterContent(usize, usize),
    // 资源叶输入与重叠载荷中的view值分开命名，不占机器参数。
    ResourceParameter(usize, usize),
    // Semantic storage input, separate from native pointer bits and parameter contents.
    ParameterStorage(usize),
    ElementComponent(usize),
    ElementParent(usize, usize),
    // Bound ordinal in the original Data.elements scope, never a machine register.
    ElementIndex(usize),
    DatasetContent(usize, usize, usize),
    // The numeric storage snapshot produced by this actual call, not a machine argument.
    MemoryValue(usize, usize),
    LoopValue(usize, usize),
    TaskResult(usize),
    TaskCompletion(Reg, usize),
    TaskWorkCompletion(u32,u32),
    // 普通调用的实际任务返回句柄所确定的来源分支。
    TaskControl(Reg),
    // 普通返回实际交接的任务来源，按原结果分量命名。
    TaskReturnSource(usize),
}
#[derive(Clone, Copy, PartialEq, Eq)]
#[repr(u32)]
pub(crate) enum IndexDomain {
    Data(usize),
    Fixed(u32),
    Tile,
    DataLength(usize),
    TileLength,
    View([ValueIdentity; 3]),
    ViewLength([ValueIdentity; 3]),
    ApplicationData(ValueIdentity),
    ApplicationLength(ValueIdentity),
    // 无符号整数关系；距离按数学整数解释，不进行机器回绕。
    Upper(ValueIdentity, u32), // value + distance <= limit
    Lower(ValueIdentity, u32), // value >= base + distance
    Room(ValueIdentity), // value + base <= u32::MAX
    Sum(ValueIdentity, ValueIdentity), // value == left + right，已证明不回绕
    Offset(ValueIdentity, u32), // value == base + amount，已证明不回绕
    Shifted(ValueIdentity, ValueIdentity, u32), // value + distance <= base + limit
    Computed(IntegerExpression),
    // Selected numeric snapshots inherit common bounds, never common value identity.
    CommonRange(ValueIdentity,Scalar,Scalar,Scalar,Scalar),
    KnownBits(Scalar,Bits,Bits),
    Floating(FloatingBound),
}

// 运算关系只引用已求值的快照；常量使用实际类型与位模式。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u32)]
pub(crate) enum Operand {
    Value(ValueIdentity),
    Constant(Scalar, Bits),
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u32)]
pub(crate) enum Selector {
    Direct(Operand),
    Affine { base: ValueIdentity, scale: i128, offset: i128 },
    Prefix(Operand),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
#[repr(u8)]
pub(crate) enum IntegerOperation { Add, Subtract, Multiply, Divide, Remainder, And, Or, Xor, ShiftLeft, ShiftRight }
// Numeric facts use eight-byte alignment. Keep the same selector without
// imposing the alignment of its affine coefficients on every captured fact.
#[repr(C, packed(8))]
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) struct IndexSelection(pub(crate) Selector);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u32)]
pub(crate) enum IntegerExpression {
    Binary(IntegerOperation, Scalar, Operand, Operand),
    Selection(IndexSelection),
}

// Predicates retain the scalar type through substitution. Floating results
// retain unordered semantics: NaN makes !(a < b) different from a >= b.
#[derive(Clone, Copy, PartialEq, Eq)]
#[repr(C)]
pub(crate) struct ScalarPredicate {
    pub(crate) op: Comparison,
    pub(crate) scalar: Scalar,
    pub(crate) a: Operand,
    pub(crate) b: Operand,
}

// The existing numeric fact owns one source snapshot and its valid integer domain.
// Upper means value <= a*d+b+c/d (a >= 0); Cast names the actual F32 conversion.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
#[repr(u8)]
pub(crate) enum FloatingForm { Cast, Upper }
#[derive(Clone, Copy, PartialEq, Eq)]
#[repr(C)]
pub(crate) struct FloatingBound {
    pub(crate) source: ValueIdentity,
    pub(crate) lower: Bits,
    pub(crate) upper: Bits,
    pub(crate) terms: [Bits; 3],
    pub(crate) scalar: Scalar,
    pub(crate) form: FloatingForm,
}

#[derive(Clone, Copy)]
#[repr(u32)]
pub(crate) enum Fact {
    Equal(ValueIdentity, ValueIdentity),
    Index(ValueIdentity, IndexDomain),
    Minimum(ValueIdentity, Scalar, Bits),
    Maximum(ValueIdentity, Scalar, Bits),
    NonZero(ValueIdentity),
    Boolean(ValueIdentity, bool),
    Below(ValueIdentity, ValueIdentity, bool, Scalar),
    Outside(ValueIdentity,IndexDomain),
    Zero(ValueIdentity),
    NotEqual(ValueIdentity, ValueIdentity),
    Predicate(ScalarPredicate, bool),
}
impl PartialEq for Fact {
    fn eq(&self, other: &Self) -> bool {
        self.cmp(other).is_eq()
    }
}
impl Eq for Fact {}

type Key = *const c_void;

// The B store uses 144-byte keys and reads their explicitly laid-out fields.
const _: () = {
    assert!(size_of::<Fact>() == 144 && align_of::<Fact>() == 8);
    assert!(size_of::<ValueIdentity>() == 32 && align_of::<ValueIdentity>() == 8);
    assert!(size_of::<IndexDomain>() == 104 && align_of::<IndexDomain>() == 8);
    assert!(size_of::<Operand>() == 40 && align_of::<Operand>() == 8);
    assert!(size_of::<Selector>() == 80 && align_of::<Selector>() == 16);
    assert!(size_of::<IntegerExpression>() == 88 && align_of::<IntegerExpression>() == 8);
    assert!(size_of::<ScalarPredicate>() == 88 && align_of::<ScalarPredicate>() == 8);
    assert!(size_of::<FloatingBound>() == 80 && align_of::<FloatingBound>() == 8);
};

unsafe extern "C" {
    #[link_name = "bootstrap.fact_key::order_identity"]
    pub(crate) fn order_identity(left: Key, right: Key) -> i32;
    #[link_name = "bootstrap.fact_key::order_domain"]
    fn order_domain(left: Key, right: Key) -> i32;
    #[link_name = "bootstrap.fact_key::order_operand"]
    fn order_operand(left: Key, right: Key) -> i32;
    #[link_name = "bootstrap.fact_key::order_selector"]
    fn order_selector(left: Key, right: Key) -> i32;
    #[link_name = "bootstrap.fact_key::order_predicate"]
    fn order_predicate(left: Key, right: Key) -> i32;
    #[link_name = "bootstrap.fact_key::order_expression"]
    fn order_expression(left: Key, right: Key) -> i32;
    #[link_name = "bootstrap.fact_key::order_floating"]
    fn order_floating(left: Key, right: Key) -> i32;
    #[link_name = "bootstrap.fact_key::order_fact<0>"]
    fn order_fact(left: Key, right: Key) -> i32;
}

macro_rules! order {
    ($key:ty, $native:ident) => {
        impl Ord for $key {
            fn cmp(&self, other: &Self) -> Ordering {
                unsafe { $native(ptr::from_ref(self).cast(), ptr::from_ref(other).cast()).cmp(&0) }
            }
        }

        impl PartialOrd for $key {
            fn partial_cmp(&self, other: &Self) -> Option<Ordering> {
                Some(self.cmp(other))
            }
        }
    };
}

order!(ValueIdentity, order_identity);
order!(IndexDomain, order_domain);
order!(Operand, order_operand);
order!(Selector, order_selector);
order!(ScalarPredicate, order_predicate);
order!(IntegerExpression, order_expression);
order!(FloatingBound, order_floating);
order!(Fact, order_fact);

type Append = unsafe extern "C" fn(Slot, *const u8, usize);

macro_rules! numeric_codec {
    ($ty:ty, $empty:expr, $write:ident, $read:ident, $writer:literal, $reader:literal) => {
        unsafe extern "C" {
            #[link_name = $writer]
            fn $write(source: Address, output: Slot, append: Append);
            #[link_name = $reader]
            fn $read(input: Bytes, position: *mut usize, output: Slot) -> ReadStatus;
        }
        impl Native for $ty {
            fn empty() -> Self {
                $empty
            }
            unsafe fn write(&self, output: Slot) {
                unsafe { $write(address(self), output, append) }
            }
            unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                let (bytes, position) = unsafe { contracts::input(context) };
                unsafe { $read(bytes, position, slot(output)) }
            }
        }
        contracts::codec!($ty);
    };
}

numeric_codec!(
    ValueIdentity,
    ValueIdentity::Register(0),
    write_identity, read_identity,
    "bootstrap.contract_codec::numeric_write_identity_key",
    "bootstrap.contract_codec::numeric_read_identity_key"
);
numeric_codec!(
    Operand,
    Operand::Value(ValueIdentity::Register(0)),
    write_operand, read_operand,
    "bootstrap.contract_codec::numeric_write_operand_key",
    "bootstrap.contract_codec::numeric_read_operand_key"
);
numeric_codec!(
    Selector,
    Selector::Direct(Operand::Value(ValueIdentity::Register(0))),
    write_selection, read_selection,
    "bootstrap.contract_codec::numeric_write_selection_key",
    "bootstrap.contract_codec::numeric_read_selection_key"
);
numeric_codec!(
    IntegerOperation,
    IntegerOperation::Add,
    write_integer, read_integer,
    "bootstrap.contract_codec::numeric_write_integer_key",
    "bootstrap.contract_codec::numeric_read_integer_key"
);
numeric_codec!(
    IntegerExpression,
    IntegerExpression::Binary(
        IntegerOperation::Add, Scalar::F32,
        Operand::Value(ValueIdentity::Register(0)), Operand::Value(ValueIdentity::Register(0)),
    ),
    write_expression, read_expression,
    "bootstrap.contract_codec::numeric_write_expression_key",
    "bootstrap.contract_codec::numeric_read_expression_key"
);
numeric_codec!(
    Comparison,
    Comparison::Equal,
    write_comparison, read_comparison,
    "bootstrap.contract_codec::numeric_write_comparison_key",
    "bootstrap.contract_codec::numeric_read_comparison_key"
);
numeric_codec!(
    FloatingForm,
    FloatingForm::Cast,
    write_floating_form, read_floating_form,
    "bootstrap.contract_codec::numeric_write_floating_form_key",
    "bootstrap.contract_codec::numeric_read_floating_form_key"
);
numeric_codec!(
    FloatingBound,
    FloatingBound {
        source: ValueIdentity::Register(0), lower: 0, upper: 0,
        terms: [0; 3], scalar: Scalar::F32, form: FloatingForm::Cast,
    },
    write_floating, read_floating,
    "bootstrap.contract_codec::numeric_write_floating_key",
    "bootstrap.contract_codec::numeric_read_floating_key"
);
numeric_codec!(
    ScalarPredicate,
    ScalarPredicate {
        op: Comparison::Equal, scalar: Scalar::F32,
        a: Operand::Value(ValueIdentity::Register(0)), b: Operand::Value(ValueIdentity::Register(0)),
    },
    write_predicate, read_predicate,
    "bootstrap.contract_codec::numeric_write_predicate_key",
    "bootstrap.contract_codec::numeric_read_predicate_key"
);
numeric_codec!(
    IndexDomain,
    IndexDomain::Tile,
    write_domain, read_domain,
    "bootstrap.contract_codec::numeric_write_domain",
    "bootstrap.contract_codec::numeric_read_domain"
);
numeric_codec!(
    Fact,
    Fact::NonZero(ValueIdentity::TileLength),
    write_fact, read_fact,
    "bootstrap.contract_codec::numeric_write_fact",
    "bootstrap.contract_codec::numeric_read_fact"
);

pub(crate) mod domains {
    use super::{IndexDomain, clear_tree};
    use crate::codec::{ReadStatus, contracts::{self, Native, Slot}};
    use std::{cmp::Ordering, iter::FusedIterator, ptr};

    // B allocates the rows and owns their order. Keys have the original
    // IndexDomain layout, and a borrowed cursor keeps the allocation stable.
    #[repr(C)]
    pub(crate) struct Domains {
        records: Slot,
        root: usize,
        count: usize,
        capacity: usize,
    }

    unsafe impl Send for Domains {}
    unsafe impl Sync for Domains {}

    #[derive(Clone, Copy, Default)]
    #[repr(C)]
    struct Cursor {
        front: usize,
        back: usize,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.proof_facts::domain_tree_copy"]
        fn copy(original: &Domains, output: &mut Domains);
        #[link_name = "bootstrap.proof_facts::domain_tree_insert"]
        fn insert(tree: &mut Domains, key: &IndexDomain) -> u32;
        #[link_name = "bootstrap.proof_facts::domain_tree_contains"]
        fn contains(tree: &Domains, key: &IndexDomain) -> u32;
        #[link_name = "bootstrap.proof_facts::domain_tree_cursor"]
        fn cursor(tree: &Domains) -> Cursor;
        #[link_name = "bootstrap.proof_facts::domain_tree_next"]
        fn next(tree: &Domains, cursor: &mut Cursor, reverse: u32) -> *const IndexDomain;
        #[link_name = "bootstrap.proof_facts::domain_tree_compare"]
        fn compare(left: &Domains, right: &Domains) -> i32;
    }

    impl Domains {
        pub(crate) const fn new() -> Self {
            Self { records: ptr::null_mut(), root: 0, count: 0, capacity: 0 }
        }

        pub(crate) fn len(&self) -> usize { self.count }

        pub(crate) fn is_empty(&self) -> bool { self.count == 0 }

        pub(crate) fn clear(&mut self) {
            unsafe { clear_tree(contracts::slot(self)) }
        }

        pub(crate) fn insert(&mut self, domain: IndexDomain) -> bool {
            unsafe { insert(self, &domain) != 0 }
        }

        pub(crate) fn contains(&self, domain: &IndexDomain) -> bool {
            unsafe { contains(self, domain) != 0 }
        }

        pub(crate) fn iter(&self) -> Iter<'_> {
            Iter { tree: Some(self), position: unsafe { cursor(self) } }
        }

    }

    impl Default for Domains {
        fn default() -> Self { Self::new() }
    }

    impl Drop for Domains {
        fn drop(&mut self) { self.clear(); }
    }

    impl Clone for Domains {
        fn clone(&self) -> Self {
            let mut result = Self::new();
            unsafe { copy(self, &mut result) };
            result
        }
    }

    impl PartialEq for Domains {
        fn eq(&self, other: &Self) -> bool {
            self.count == other.count && self.cmp(other).is_eq()
        }
    }
    impl Eq for Domains {}
    impl PartialOrd for Domains {
        fn partial_cmp(&self, other: &Self) -> Option<Ordering> {
            Some(self.cmp(other))
        }
    }
    impl Ord for Domains {
        fn cmp(&self, other: &Self) -> Ordering {
            unsafe { compare(self, other).cmp(&0) }
        }
    }

    impl Extend<IndexDomain> for Domains {
        fn extend<I: IntoIterator<Item = IndexDomain>>(&mut self, values: I) {
            for value in values { self.insert(value); }
        }
    }

    impl FromIterator<IndexDomain> for Domains {
        fn from_iter<I: IntoIterator<Item = IndexDomain>>(values: I) -> Self {
            let mut result = Self::new();
            result.extend(values);
            result
        }
    }

    impl<const N: usize> From<[IndexDomain; N]> for Domains {
        fn from(values: [IndexDomain; N]) -> Self {
            values.into_iter().collect()
        }
    }

    impl Native for Domains {
        fn empty() -> Self { Self::new() }

        unsafe fn write(&self, output: Slot) {
            unsafe { contracts::write_iter(self.iter(), self.len(), output) }
        }

        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            unsafe { contracts::read_elements(context, &mut |domain| { output.insert(domain); }) }
        }
    }

    #[derive(Clone, Default)]
    pub(crate) struct Iter<'a> {
        tree: Option<&'a Domains>,
        position: Cursor,
    }
    impl<'a> Iterator for Iter<'a> {
        type Item = &'a IndexDomain;
        fn next(&mut self) -> Option<Self::Item> {
            unsafe { next(self.tree?, &mut self.position, 0).as_ref() }
        }
    }
    impl DoubleEndedIterator for Iter<'_> {
        fn next_back(&mut self) -> Option<Self::Item> {
            unsafe { next(self.tree?, &mut self.position, 1).as_ref() }
        }
    }
    impl FusedIterator for Iter<'_> {}

    impl<'a> IntoIterator for &'a Domains {
        type Item = &'a IndexDomain;
        type IntoIter = Iter<'a>;
        fn into_iter(self) -> Self::IntoIter { self.iter() }
    }

    pub(crate) struct IntoIter {
        tree: Domains,
        position: Cursor,
    }
    impl Iterator for IntoIter {
        type Item = IndexDomain;
        fn next(&mut self) -> Option<Self::Item> {
            unsafe { next(&self.tree, &mut self.position, 0).as_ref().copied() }
        }
    }
    impl IntoIterator for Domains {
        type Item = IndexDomain;
        type IntoIter = IntoIter;
        fn into_iter(self) -> Self::IntoIter {
            let position = unsafe { cursor(&self) };
            IntoIter { tree: self, position }
        }
    }
}
