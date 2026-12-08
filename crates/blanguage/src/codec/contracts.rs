//! Typed synchronous construction at the existing Rust/B contract boundary.
//! The fixed B functions own byte order, tags and traversal. This module only
//! borrows original values and moves actual Rust values into their containers.
pub(crate) use super::types::Bytes;
use super::types::reading;
use super::{ReadStatus, Reader, Result, Writer};
use std::{
    collections::{BTreeMap, BTreeSet},
    ffi::c_void,
    ptr,
    sync::Arc,
};
pub(crate) type Address = *const c_void;
pub(crate) type Slot = *mut c_void;
pub(crate) type Write = unsafe extern "C" fn(Address, Slot);
pub(crate) type Read = unsafe extern "C" fn(Slot, Slot) -> ReadStatus;
pub(crate) fn address<T>(v: &T) -> Address {
    ptr::from_ref(v).cast()
}
pub(crate) fn slot<T>(v: &mut T) -> Slot {
    ptr::from_mut(v).cast()
}
pub(crate) trait Native: Sized {
    fn empty() -> Self;
    unsafe fn write(&self, output: Slot);
    unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus;
}
#[cfg(feature = "linker")]
unsafe extern "C" fn read_optional<T: Native>(context: Slot, output: Slot) -> ReadStatus {
    let mut value = T::empty();
    let status = unsafe { T::read(context, &mut value) };
    if status == ReadStatus::Success {
        unsafe { *output.cast::<Option<T>>() = Some(value) };
    }
    status
}

pub(crate) fn empty<T: Native>() -> T {
    T::empty()
}

pub(crate) fn encode<T: Native>(value: &T, writer: &mut Writer) {
    unsafe { value.write(slot(writer)) }
}

#[cfg(feature = "linker")]
pub(crate) type ReleaseRelation = unsafe extern "C" fn(Address);

#[cfg(feature = "linker")]
#[derive(Default)]
#[repr(C)]
struct RelationRows {
    records: Slot,
    root: u64,
    count: u64,
    capacity: u64,
}

#[cfg(feature = "linker")]
#[derive(Default)]
pub(crate) struct Relations<const INDEXED: bool> {
    rows: RelationRows,
    release: Option<ReleaseRelation>,
}

#[cfg(feature = "linker")]
pub(crate) type EncodedRelations = Relations<true>;

#[cfg(feature = "linker")]
pub(crate) type DecodedRelations = Relations<false>;

#[cfg(feature = "linker")]
impl<const INDEXED: bool> Relations<INDEXED> {
    pub(crate) fn writable(&mut self, release: ReleaseRelation) -> Slot {
        self.release = Some(release);
        slot(&mut self.rows)
    }

    pub(crate) fn clear(&mut self) {
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_clear_relations"]
            fn clear(rows: Slot, indexed: u32, release: ReleaseRelation);
        }
        if let Some(release) = self.release.take() {
            unsafe { clear(slot(&mut self.rows), u32::from(INDEXED), release) };
        }
    }
}

#[cfg(feature = "linker")]
impl<const INDEXED: bool> Drop for Relations<INDEXED> {
    fn drop(&mut self) {
        self.clear();
    }
}

#[cfg(feature = "linker")]
pub(crate) unsafe fn encoded_relations(output: Slot, release: ReleaseRelation) -> Slot {
    let relations = unsafe { &mut *ptr::addr_of_mut!((*output.cast::<Writer>()).1) };
    relations.writable(release)
}

#[cfg(feature = "linker")]
pub(crate) use reading::decoded_relations;

pub(crate) fn decode<T: Native>(reader: &mut Reader<'_>) -> Result<T> {
    reading::with_context(reader, |context| {
        let mut value = T::empty();
        let status = unsafe { T::read(context, &mut value) };
        (status, value)
    })
}
pub(crate) unsafe extern "C" fn write_value<T: Native>(value: Address, output: Slot) {
    unsafe { (&*value.cast::<T>()).write(output) }
}
/// The pointed-to slice reference borrows its original image through this synchronous call.
pub(crate) unsafe extern "C" fn write_slice_value<T: Native>(value: Address, output: Slot) {
    unsafe { write_slice(&*value.cast::<&[T]>(), output) }
}
pub(crate) unsafe extern "C" fn read_value<T: Native>(context: Slot, output: Slot) -> ReadStatus {
    unsafe { T::read(context, &mut *output.cast::<T>()) }
}
pub(crate) unsafe extern "C" fn append(output: Slot, bytes: *const u8, count: usize) {
    let destination = unsafe { &mut *ptr::addr_of_mut!((*output.cast::<Writer>()).0) };
    destination.extend_from_slice(unsafe { std::slice::from_raw_parts(bytes, count) });
}
pub(crate) unsafe fn input(context: Slot) -> (Bytes, *mut usize) {
    unsafe { reading::input(context) }
}
pub(crate) unsafe fn fail(
    context: Slot,
    message: impl Into<Box<dyn std::error::Error>>,
) -> ReadStatus {
    unsafe { reading::fail(context, message.into()) }
}
pub(crate) unsafe fn finish<T>(context: Slot, result: Result<T>, output: &mut T) -> ReadStatus {
    match result {
        Ok(value) => {
            *output = value;
            ReadStatus::Success
        }
        Err(error) => unsafe { reading::fail(context, error) },
    }
}
macro_rules! codec {
    ($ty:ty) => {
        impl $crate::codec::Encode for $ty {
            fn encode(&self, w: &mut $crate::codec::Writer) {
                $crate::codec::contracts::encode(self, w)
            }
        }
        impl $crate::codec::Decode for $ty {
            fn decode(r: &mut $crate::codec::Reader<'_>) -> $crate::codec::Result<Self> {
                $crate::codec::contracts::decode(r)
            }
        }
    };
}
pub(crate) use codec;
#[repr(C)]
#[derive(Clone, Copy)]
pub(crate) struct PairFields {
    pub(crate) first: Slot,
    pub(crate) second: Slot,
}
#[repr(C)]
pub(crate) struct PairWriter {
    pub(crate) first: Write,
    pub(crate) second: Write,
}
#[repr(C)]
pub(crate) struct PairReader {
    pub(crate) first: Read,
    pub(crate) second: Read,
}
unsafe extern "C" {
    #[link_name = "codec.value_format::contract_write_sequence"]
    fn write_sequence(
        count: usize,
        iterator: Slot,
        output: Slot,
        next: unsafe extern "C" fn(Slot) -> Address,
        element: Write,
        append: unsafe extern "C" fn(Slot, *const u8, usize),
    );
    #[link_name = "codec.value_format::contract_read_sequence"]
    fn read_sequence(
        input: Bytes,
        position: *mut usize,
        context: Slot,
        output: Slot,
        push: Read,
    ) -> ReadStatus;
    #[link_name = "codec.value_format::contract_write_option"]
    fn write_option(
        value: Address,
        output: Slot,
        element: Write,
        append: unsafe extern "C" fn(Slot, *const u8, usize),
    );
    #[link_name = "codec.value_format::contract_read_option"]
    fn read_option(
        input: Bytes,
        position: *mut usize,
        context: Slot,
        output: Slot,
        some: Read,
        none: unsafe extern "C" fn(Slot),
    ) -> ReadStatus;
    #[link_name = "codec.value_format::contract_write_pair"]
    fn write_pair(output: Slot, fields: PairFields, host: PairWriter);
    #[link_name = "codec.value_format::contract_read_pair"]
    fn read_pair(context: Slot, fields: PairFields, host: PairReader) -> ReadStatus;
}
unsafe extern "C" fn next<'a, T: 'a, I: Iterator<Item = &'a T>>(iterator: Slot) -> Address {
    unsafe { &mut *iterator.cast::<I>() }.next().map_or(ptr::null(), address)
}
pub(crate) unsafe fn write_iter<'a, T: Native + 'a, I: Iterator<Item = &'a T>>(
    mut iterator: I, count: usize, output: Slot,
) {
    unsafe {
        write_sequence(count, slot(&mut iterator), output, next::<T, I>, write_value::<T>, append)
    }
}
pub(crate) unsafe fn write_slice<T: Native>(values: &[T], output: Slot) {
    unsafe { write_iter(values.iter(), values.len(), output) }
}
pub(crate) unsafe extern "C" fn write_slice_pair_value<T: Native>(value: Address, output: Slot) {
    let [first, second] = unsafe { *value.cast::<[&[T]; 2]>() };
    unsafe { write_iter(first.iter().chain(second), first.len() + second.len(), output) }
}
unsafe extern "C" fn push<T: Native, F: FnMut(T)>(context: Slot, output: Slot) -> ReadStatus {
    let mut value = T::empty();
    let status = unsafe { T::read(context, &mut value) };
    if status == ReadStatus::Success {
        let receive = unsafe { &mut *output.cast::<F>() };
        receive(value);
    }
    status
}
pub(crate) unsafe fn read_elements<T: Native, F: FnMut(T)>(
    context: Slot, receive: &mut F,
) -> ReadStatus {
    let (bytes, position) = unsafe { input(context) };
    unsafe { read_sequence(bytes, position, context, slot(receive), push::<T, F>) }
}
impl<T: Native> Native for Vec<T> {
    fn empty() -> Self {
        Vec::new()
    }
    unsafe fn write(&self, output: Slot) {
        unsafe { write_slice(self, output) }
    }
    unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
        unsafe { read_elements(context, &mut |value| output.push(value)) }
    }
}
unsafe extern "C" fn some<T: Native>(context: Slot, output: Slot) -> ReadStatus {
    let mut value = T::empty();
    let status = unsafe { T::read(context, &mut value) };
    if status == ReadStatus::Success {
        unsafe { *output.cast::<Option<T>>() = Some(value) }
    }
    status
}
unsafe extern "C" fn none<T>(output: Slot) {
    unsafe { *output.cast::<Option<T>>() = None }
}
impl<T: Native> Native for Option<T> {
    fn empty() -> Self {
        None
    }
    unsafe fn write(&self, output: Slot) {
        unsafe {
            write_option(
                self.as_ref().map_or(ptr::null(), address),
                output,
                write_value::<T>,
                append,
            )
        }
    }
    unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
        let (bytes, position) = unsafe { input(context) };
        unsafe { read_option(bytes, position, context, slot(output), some::<T>, none::<T>) }
    }
}
impl<T: Native> Native for Box<T> {
    fn empty() -> Self {
        Box::new(T::empty())
    }
    unsafe fn write(&self, output: Slot) {
        unsafe { (**self).write(output) }
    }
    unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
        unsafe { T::read(context, output.as_mut()) }
    }
}
impl<T: Native + Clone> Native for Arc<T> {
    fn empty() -> Self {
        Arc::new(T::empty())
    }
    unsafe fn write(&self, output: Slot) {
        unsafe { (**self).write(output) }
    }
    unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
        unsafe { T::read(context, Arc::make_mut(output)) }
    }
}
impl<A: Native, B: Native> Native for (A, B) {
    fn empty() -> Self {
        (A::empty(), B::empty())
    }
    unsafe fn write(&self, output: Slot) {
        unsafe {
            write_pair(
                output,
                PairFields {
                    first: address(&self.0).cast_mut(),
                    second: address(&self.1).cast_mut(),
                },
                PairWriter {
                    first: write_value::<A>,
                    second: write_value::<B>,
                },
            )
        }
    }
    unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
        unsafe {
            read_pair(
                context,
                PairFields {
                    first: slot(&mut output.0),
                    second: slot(&mut output.1),
                },
                PairReader {
                    first: read_value::<A>,
                    second: read_value::<B>,
                },
            )
        }
    }
}
unsafe extern "C" fn next_set<'a, T: Ord + 'a>(iterator: Slot) -> Address {
    unsafe { &mut *iterator.cast::<std::collections::btree_set::Iter<'a, T>>() }
        .next()
        .map_or(ptr::null(), address)
}
unsafe extern "C" fn insert_set<T: Native + Ord>(context: Slot, output: Slot) -> ReadStatus {
    let mut value = T::empty();
    let status = unsafe { T::read(context, &mut value) };
    if status == ReadStatus::Success {
        unsafe { &mut *output.cast::<BTreeSet<T>>() }.insert(value);
    }
    status
}
impl<T: Native + Ord> Native for BTreeSet<T> {
    fn empty() -> Self {
        BTreeSet::new()
    }
    unsafe fn write(&self, output: Slot) {
        let mut iterator = self.iter();
        unsafe {
            write_sequence(
                self.len(),
                slot(&mut iterator),
                output,
                next_set::<T>,
                write_value::<T>,
                append,
            )
        }
    }
    unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
        let (bytes, position) = unsafe { input(context) };
        unsafe { read_sequence(bytes, position, context, slot(output), insert_set::<T>) }
    }
}
struct EntryIterator<I: Iterator> {
    iterator: I,
    current: Option<I::Item>,
}

unsafe extern "C" fn next_entry<I: Iterator>(iterator: Slot) -> Address {
    let iterator = unsafe { &mut *iterator.cast::<EntryIterator<I>>() };
    iterator.current = iterator.iterator.next();
    iterator.current.as_ref().map_or(ptr::null(), address)
}
unsafe extern "C" fn write_entry<K: Native, V: Native>(source: Address, output: Slot) {
    let (key, value) = unsafe { &*source.cast::<(&K, &V)>() };
    unsafe {
        write_pair(
            output,
            PairFields {
                first: address(*key).cast_mut(),
                second: address(*value).cast_mut(),
            },
            PairWriter {
                first: write_value::<K>,
                second: write_value::<V>,
            },
        )
    }
}
unsafe extern "C" fn insert_map<K: Native + Ord, V: Native>(
    context: Slot,
    output: Slot,
) -> ReadStatus {
    let mut value = <(K, V)>::empty();
    let status = unsafe { <(K, V)>::read(context, &mut value) };
    if status == ReadStatus::Success {
        unsafe { &mut *output.cast::<BTreeMap<K, V>>() }.insert(value.0, value.1);
    }
    status
}
impl<K: Native + Ord, V: Native> Native for BTreeMap<K, V> {
    fn empty() -> Self {
        BTreeMap::new()
    }
    unsafe fn write(&self, output: Slot) {
        unsafe { write_map_with(self, output, write_entry::<K, V>) }
    }
    unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
        unsafe { read_entries(context, slot(output), insert_map::<K, V>) }
    }
}

impl<T: Native> Native for Arc<[T]> {
    fn empty() -> Self {
        Arc::from([])
    }
    unsafe fn write(&self, output: Slot) {
        unsafe { write_slice(self, output) }
    }
    unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
        let mut value = Vec::<T>::new();
        let status = unsafe { Vec::<T>::read(context, &mut value) };
        if status == ReadStatus::Success {
            *output = value.into();
        }
        status
    }
}
impl Native for u8 {
    fn empty() -> Self {
        0
    }
    unsafe fn write(&self, output: Slot) {
        unsafe extern "C" {
            #[link_name = "codec.value_format::contract_write_u8"]
            fn write(value: u8, output: Slot, append: unsafe extern "C" fn(Slot, *const u8, usize));
        }
        unsafe { write(*self, output, append) }
    }
    unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
        unsafe extern "C" {
            #[link_name = "codec.value_format::contract_read_u8"]
            fn read(input: Bytes, position: *mut usize, output: *mut u8) -> ReadStatus;
        }
        let (bytes, position) = unsafe { input(context) };
        unsafe { read(bytes, position, output) }
    }
}
impl Native for u16 {
    fn empty() -> Self {
        0
    }
    unsafe fn write(&self, output: Slot) {
        unsafe extern "C" {
            #[link_name = "codec.value_format::contract_write_u16"]
            fn write(
                value: u16,
                output: Slot,
                append: unsafe extern "C" fn(Slot, *const u8, usize),
            );
        }
        unsafe { write(*self, output, append) }
    }
    unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
        unsafe extern "C" {
            #[link_name = "codec.value_format::contract_read_u16"]
            fn read(input: Bytes, position: *mut usize, output: *mut u16) -> ReadStatus;
        }
        let (bytes, position) = unsafe { input(context) };
        unsafe { read(bytes, position, output) }
    }
}
impl Native for u32 {
    fn empty() -> Self {
        0
    }
    unsafe fn write(&self, output: Slot) {
        unsafe extern "C" {
            #[link_name = "codec.value_format::contract_write_u32"]
            fn write(
                value: u32,
                output: Slot,
                append: unsafe extern "C" fn(Slot, *const u8, usize),
            );
        }
        unsafe { write(*self, output, append) }
    }
    unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
        unsafe extern "C" {
            #[link_name = "codec.value_format::contract_read_u32"]
            fn read(input: Bytes, position: *mut usize, output: *mut u32) -> ReadStatus;
        }
        let (bytes, position) = unsafe { input(context) };
        unsafe { read(bytes, position, output) }
    }
}
impl Native for u64 {
    fn empty() -> Self {
        0
    }
    unsafe fn write(&self, output: Slot) {
        unsafe extern "C" {
            #[link_name = "codec.value_format::contract_write_u64"]
            fn write(
                value: u64,
                output: Slot,
                append: unsafe extern "C" fn(Slot, *const u8, usize),
            );
        }
        unsafe { write(*self, output, append) }
    }
    unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
        unsafe extern "C" {
            #[link_name = "codec.value_format::contract_read_u64"]
            fn read(input: Bytes, position: *mut usize, output: *mut u64) -> ReadStatus;
        }
        let (bytes, position) = unsafe { input(context) };
        unsafe { read(bytes, position, output) }
    }
}
impl Native for usize {
    fn empty() -> Self {
        0
    }
    unsafe fn write(&self, output: Slot) {
        unsafe extern "C" {
            #[link_name = "codec.value_format::contract_write_usize"]
            fn write(
                value: usize,
                output: Slot,
                append: unsafe extern "C" fn(Slot, *const u8, usize),
            );
        }
        unsafe { write(*self, output, append) }
    }
    unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
        unsafe extern "C" {
            #[link_name = "codec.value_format::contract_read_usize"]
            fn read(input: Bytes, position: *mut usize, output: *mut usize) -> ReadStatus;
        }
        let (bytes, position) = unsafe { input(context) };
        unsafe { read(bytes, position, output) }
    }
}
impl Native for bool {
    fn empty() -> Self {
        false
    }
    unsafe fn write(&self, output: Slot) {
        unsafe extern "C" {
            #[link_name = "codec.value_format::contract_write_bool"]
            fn write(
                value: u32,
                output: Slot,
                append: unsafe extern "C" fn(Slot, *const u8, usize),
            );
        }
        unsafe { write(u32::from(*self), output, append) }
    }
    unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
        unsafe extern "C" {
            #[link_name = "codec.value_format::contract_read_bool"]
            fn read(input: Bytes, position: *mut usize, output: *mut u32) -> ReadStatus;
        }
        let (bytes, position) = unsafe { input(context) };
        let mut value = 0u32;
        let status = unsafe { read(bytes, position, &mut value) };
        if status == ReadStatus::Success {
            *output = value != 0;
        }
        status
    }
}
impl Native for String {
    fn empty() -> Self {
        String::new()
    }
    unsafe fn write(&self, output: Slot) {
        unsafe extern "C" {
            #[link_name = "codec.value_format::contract_write_text"]
            fn write(
                value: Bytes,
                output: Slot,
                append: unsafe extern "C" fn(Slot, *const u8, usize),
            );
        }
        unsafe {
            write(
                Bytes {
                    data: self.as_ptr(),
                    count: self.len(),
                },
                output,
                append,
            )
        }
    }
    unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
        unsafe extern "C" {
            #[link_name = "codec.value_format::contract_read_text"]
            fn read(
                input: Bytes,
                position: *mut usize,
                context: Slot,
                output: Slot,
                text: unsafe extern "C" fn(Slot, Slot, Bytes) -> ReadStatus,
            ) -> ReadStatus;
        }
        let (bytes, position) = unsafe { input(context) };
        unsafe { read(bytes, position, context, slot(output), reading::native_text) }
    }
}
pub(crate) unsafe fn write_map_with<K: Ord, V>(
    values: &BTreeMap<K, V>,
    output: Slot,
    element: Write,
) {
    unsafe { write_entries(values.len(), values.iter(), output, element) }
}

pub(crate) unsafe fn write_entries<I: Iterator>(
    count: usize,
    entries: I,
    output: Slot,
    element: Write,
) {
    let mut iterator = EntryIterator { iterator: entries, current: None };
    unsafe {
        write_sequence(count, slot(&mut iterator), output, next_entry::<I>, element, append)
    }
}

pub(crate) unsafe fn read_entries(context: Slot, output: Slot, element: Read) -> ReadStatus {
    let (bytes, position) = unsafe { input(context) };
    unsafe { read_sequence(bytes, position, context, output, element) }
}
pub(crate) unsafe fn write_pair_with(
    first: Address,
    second: Address,
    output: Slot,
    a: Write,
    b: Write,
) {
    unsafe {
        write_pair(
            output,
            PairFields {
                first: first.cast_mut(),
                second: second.cast_mut(),
            },
            PairWriter {
                first: a,
                second: b,
            },
        )
    }
}
#[repr(C)]
struct NativeSpan {
    data: Address,
    count: usize,
    stride: usize,
}
pub(crate) unsafe fn write_trimmed<T: Native>(
    values: &[T],
    output: Slot,
    is_empty: unsafe extern "C" fn(Address) -> u32,
) {
    unsafe extern "C" {
        #[link_name = "codec.value_format::contract_write_trimmed"]
        fn write(
            values: NativeSpan,
            output: Slot,
            is_empty: unsafe extern "C" fn(Address) -> u32,
            element: Write,
            append: unsafe extern "C" fn(Slot, *const u8, usize),
        );
    }
    unsafe {
        write(
            NativeSpan {
                data: values.as_ptr().cast(),
                count: values.len(),
                stride: size_of::<T>(),
            },
            output,
            is_empty,
            write_value::<T>,
            append,
        )
    }
}

#[repr(C)]
struct TripleFields { first: Slot, second: Slot, third: Slot }
#[repr(C)]
struct TripleWriter { first: Write, second: Write, third: Write }
#[repr(C)]
struct TripleReader { first: Read, second: Read, third: Read }
unsafe extern "C" {
    #[link_name = "codec.value_format::contract_write_triple"]
    fn write_triple(output: Slot, fields: TripleFields, host: TripleWriter);
    #[link_name = "codec.value_format::contract_read_triple"]
    fn read_triple(context: Slot, fields: TripleFields, host: TripleReader) -> ReadStatus;
}
impl<A: Native, B: Native, C: Native> Native for (A, B, C) {
    fn empty() -> Self { (A::empty(), B::empty(), C::empty()) }
    unsafe fn write(&self, output: Slot) {
        unsafe { write_triple(output,TripleFields {
            first: address(&self.0).cast_mut(),second: address(&self.1).cast_mut(),third: address(&self.2).cast_mut(),
        },TripleWriter {first: write_value::<A>,second: write_value::<B>,third: write_value::<C>}) }
    }
    unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
        unsafe { read_triple(context,TripleFields {
            first: slot(&mut output.0),second: slot(&mut output.1),third: slot(&mut output.2),
        },TripleReader {first: read_value::<A>,second: read_value::<B>,third: read_value::<C>}) }
    }
}

// Expand physical typed projections at the existing synchronous codec boundary.
macro_rules! native_impl {
    ([], $ty:ty, $body:tt) => { impl $crate::codec::contracts::Native for $ty $body };
    ([$generic:ident], $ty:ty, $body:tt) => {
        $crate::codec::contracts::native_impl!([($generic: $crate::codec::contracts::Native)], $ty, $body);
    };
    ([($($generic:tt)+)], $ty:ty, $body:tt) => { impl<$($generic)+> $crate::codec::contracts::Native for $ty $body };
}
macro_rules! native_codecs {
    ([], $ty:ty) => { $crate::codec::contracts::codec!($ty); };
    ([$generic:ident], $ty:ty) => {
        $crate::codec::contracts::native_codecs!([($generic: $crate::codec::contracts::Native)], $ty);
    };
    ([($($generic:tt)+)], $ty:ty) => {
        impl<$($generic)+> $crate::codec::Encode for $ty {
            fn encode(&self, writer: &mut $crate::codec::Writer) { $crate::codec::contracts::encode(self, writer) }
        }
        impl<$($generic)+> $crate::codec::Decode for $ty {
            fn decode(reader: &mut $crate::codec::Reader<'_>) -> $crate::codec::Result<Self> { $crate::codec::contracts::decode(reader) }
        }
    };
}
macro_rules! projected_record {
    (@ $generic:tt,$ty:ty,$write:literal,$read:literal,{$($field:ident:$kind:ty),+$(,)?},{$($(#[$attribute:meta])* $extra:ident:$value:expr),*$(,)?}) => {
        const _: () = {
            #[repr(C)] struct Fields { $($field: $crate::codec::contracts::Slot,)+ }
            #[repr(C)] struct Writer { $($field: $crate::codec::contracts::Write,)+ }
            #[repr(C)] struct Reader { $($field: $crate::codec::contracts::Read,)+ }
            unsafe extern "C" {
                #[link_name = $write] fn write(output: $crate::codec::contracts::Slot, fields: Fields, host: Writer);
                #[link_name = $read] fn read(context: $crate::codec::contracts::Slot, fields: Fields, host: Reader) -> $crate::codec::ReadStatus;
            }
            $crate::codec::contracts::native_impl!($generic,$ty,{
                fn empty() -> Self { Self { $($field: <$kind as $crate::codec::contracts::Native>::empty(),)+ $($(#[$attribute])* $extra:$value,)* } }
                unsafe fn write(&self, output: $crate::codec::contracts::Slot) {
                    unsafe { write(output,
                        Fields { $($field: $crate::codec::contracts::address(&self.$field).cast_mut(),)+ },
                        Writer { $($field: $crate::codec::contracts::write_value::<$kind>,)+ }) }
                }
                unsafe fn read(context: $crate::codec::contracts::Slot, output: &mut Self) -> $crate::codec::ReadStatus {
                    unsafe { read(context,
                        Fields { $($field: $crate::codec::contracts::slot(&mut output.$field),)+ },
                        Reader { $($field: $crate::codec::contracts::read_value::<$kind>,)+ }) }
                }
            });
            $crate::codec::contracts::native_codecs!($generic,$ty);
        };
    };
    ($ty:ty,$write:literal,$read:literal,{$($field:ident:$kind:ty),+$(,)?}) => {
        $crate::codec::contracts::projected_record!(@ [],$ty,$write,$read,{$($field:$kind,)+},{});
    };
}
pub(crate) use {native_impl,native_codecs,projected_record};

#[cfg(feature = "linker")]
pub(crate) mod results {
    use super::{self as contracts, Address, Bytes, Native, Read, ReadStatus, Slot, Write, read_optional};
    use crate::{ast::Access, compiled_facts::conditions::Condition, ir::{Bits, Reg, Ty}};
    use std::mem::MaybeUninit;
    use crate::compiled_facts::ValueIdentity;

    #[derive(Clone)]
    pub(crate) struct Value<Proof> {
        pub(crate) proof: Proof,
        // 尚未由绑定、参数、返回值或显式构造固定类型的数值字面量表达式。
        pub(crate) literal: bool,
        pub(crate) ty: Ty,
        pub(crate) regs: Vec<Reg>,
        pub(crate) uniform: bool,
        pub(crate) constant: Option<Vec<Bits>>,
    }

    impl<View: crate::compiled_facts::columns::ProofColumnElement,
         OptionalAddress: crate::compiled_facts::columns::ProofColumnElement>
        Value<crate::compiled_facts::columns::ProofRecord<View, OptionalAddress>>
    {
        pub(crate) fn identity(&self) -> ValueIdentity {
            self.component_identity(0)
        }
        pub(crate) fn component_identity(&self, index: usize) -> ValueIdentity {
            self.proof
                .origins
                .get(index)
                .and_then(|origins| origins.first())
                .copied()
                .unwrap_or(ValueIdentity::Register(self.regs[index]))
        }
    }

    crate::codec::contracts::projected_record!(@ [Proof], Value<Proof>,
        "bootstrap.contract_codec::contract_write_value", "bootstrap.contract_codec::contract_read_value", {
            proof: Proof,
            literal: bool,
            ty: Ty,
            regs: Vec<Reg>,
            uniform: bool,
            constant: Option<Vec<Bits>>,
        }, {});

    // B reads and writes the tag and the boxed payload in their original layout.
    #[derive(Clone)]
    #[repr(C, u32)]
    pub(crate) enum Returned<Proof, Owner, Place, Residency, Prefixes, Position> {
        Unit = 0,
        Value(Box<Value<Proof>>) = 1,
        Dataset(Box<Data<Proof, Owner, Place, Residency, Prefixes, Position>>) = 2,
        OwnedValue(Box<OwnedValue<Proof, Owner, Place, Residency, Prefixes, Position>>) = 3,
    }

    #[derive(Clone)]
    pub(crate) struct OwnedValue<Proof, Owner, Place, Residency, Prefixes, Position> {
        pub(crate) value: Value<Proof>,
        pub(crate) payloads: Vec<Option<Box<Returned<Proof, Owner, Place, Residency, Prefixes, Position>>>>,
        pub(crate) ownership: Owner,
        pub(crate) place: Option<Place>,
        pub(crate) declaration: usize,
    }

    crate::codec::contracts::projected_record!(@ [(Proof: Native, Owner: Native, Place, Residency: Native, Prefixes: Native, Position)],
        OwnedValue<Proof, Owner, Place, Residency, Prefixes, Position>,
        "bootstrap.contract_codec::contract_write_owned_value_payload", "bootstrap.contract_codec::contract_read_owned_value_payload", {
            value: Value<Proof>,
            payloads: Vec<Option<Box<Returned<Proof, Owner, Place, Residency, Prefixes, Position>>>>,
            ownership: Owner,
        }, { place: None, declaration: 0 });

    #[derive(Clone)]
    pub(crate) struct Data<Proof, Owner, Place, Residency, Prefixes, Position> {
        // Frame-owned storage has a u32 handle. An invocation borrow has its actual u64 address.
        pub(crate) root: Value<Proof>,
        pub(crate) place: Option<Place>,
        pub(crate) initialization: Option<Position>,
        pub(crate) ty: Ty,
        pub(crate) length: Value<Proof>,
        pub(crate) ownership: Owner,
        pub(crate) access: Access,
        pub(crate) count: Option<u32>,
        pub(crate) residency: Residency,
        pub(crate) layout: DataLayout<Proof>,
        pub(crate) elements: ElementFacts<Returned<Proof, Owner, Place, Residency, Prefixes, Position>>,
        pub(crate) prefixes: Prefixes,
    }

    crate::codec::contracts::projected_record!(@ [(Proof: Native, Owner: Native, Place, Residency: Native, Prefixes: Native, Position)],
        Data<Proof, Owner, Place, Residency, Prefixes, Position>,
        "bootstrap.contract_codec::contract_write_data_payload", "bootstrap.contract_codec::contract_read_data_payload", {
            root: Value<Proof>,
            ty: Ty,
            length: Value<Proof>,
            ownership: Owner,
            access: Access,
            count: Option<u32>,
            residency: Residency,
            layout: DataLayout<Proof>,
            elements: ElementFacts<Returned<Proof, Owner, Place, Residency, Prefixes, Position>>,
            prefixes: Prefixes,
        }, { place: None, initialization: None });

    // Element facts describe the dataset's values. Storage and lifetime stay with Data.
    #[derive(Clone, Default)]
    #[repr(C, u32)]
    pub(crate) enum ElementFacts<Result> {
        #[default]
        Unknown = 0,
        Input(Condition) = 5,
        Known(Box<Result>) = 1,
        Cleanup(Condition) = 2,
        Common(Box<ElementFacts<Result>>, Box<ElementFacts<Result>>) = 3,
        Selected(Box<Condition>, Box<ElementFacts<Result>>, Box<ElementFacts<Result>>) = 4,
    }

    #[repr(u32)]
    #[derive(Clone, Copy)]
    enum ElementFactsKind { Unknown, Known, Cleanup, Common, Selected, Input }

    #[repr(C)]
    #[derive(Default)]
    struct ElementFactsFields {
        result: Slot,
        when: Slot,
        first: Slot,
        second: Slot,
    }

    #[repr(C)]
    struct ElementFactsWriter { result: Write, when: Write, child: Write }

    #[repr(C)]
    struct ElementFactsReader { result: Read, when: Read, child: Read }

    unsafe extern "C" {
        #[link_name = "bootstrap.contract_codec::contract_write_element_facts"]
        fn write_element_facts(output: Slot, kind: ElementFactsKind, fields: ElementFactsFields,
            host: ElementFactsWriter, append: unsafe extern "C" fn(Slot, *const u8, usize));
        #[link_name = "bootstrap.contract_codec::contract_read_element_facts"]
        fn read_element_facts(input: Bytes, position: *mut usize, context: Slot, fields: ElementFactsFields,
            host: ElementFactsReader, kind: &mut ElementFactsKind) -> ReadStatus;
    }

    impl<Result: Native> Native for ElementFacts<Result> {
        fn empty() -> Self { Self::Unknown }

        unsafe fn write(&self, output: Slot) {
            let mut fields = ElementFactsFields::default();
            let kind = match self {
                Self::Unknown => ElementFactsKind::Unknown,
                Self::Known(value) => {
                    fields.result = contracts::address(value.as_ref()).cast_mut();
                    ElementFactsKind::Known
                }
                Self::Cleanup(when) => {
                    fields.when = contracts::address(when).cast_mut();
                    ElementFactsKind::Cleanup
                }
                Self::Common(first, second) => {
                    fields.first = contracts::address(first.as_ref()).cast_mut();
                    fields.second = contracts::address(second.as_ref()).cast_mut();
                    ElementFactsKind::Common
                }
                Self::Selected(when, first, second) => {
                    fields.when = contracts::address(when.as_ref()).cast_mut();
                    fields.first = contracts::address(first.as_ref()).cast_mut();
                    fields.second = contracts::address(second.as_ref()).cast_mut();
                    ElementFactsKind::Selected
                }
                Self::Input(when) => {
                    fields.when = contracts::address(when).cast_mut();
                    ElementFactsKind::Input
                }
            };
            let host = ElementFactsWriter {
                result: contracts::write_value::<Result>,
                when: contracts::write_value::<Condition>,
                child: contracts::write_value::<Self>,
            };
            unsafe { write_element_facts(output, kind, fields, host, contracts::append) };
        }

        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            let (input, position) = unsafe { contracts::input(context) };
            let mut result = None::<Box<Result>>;
            let mut when = None::<Condition>;
            let mut first = None::<Box<Self>>;
            let mut second = None::<Box<Self>>;
            let fields = ElementFactsFields {
                result: contracts::slot(&mut result),
                when: contracts::slot(&mut when),
                first: contracts::slot(&mut first),
                second: contracts::slot(&mut second),
            };
            let host = ElementFactsReader {
                result: read_optional::<Box<Result>>,
                when: read_optional::<Condition>,
                child: read_optional::<Box<Self>>,
            };
            let mut kind = ElementFactsKind::Unknown;
            let status = unsafe { read_element_facts(input, position, context, fields, host, &mut kind) };
            if status == ReadStatus::Success {
                *output = match kind {
                    ElementFactsKind::Unknown => Self::Unknown,
                    ElementFactsKind::Known => Self::Known(result.unwrap()),
                    ElementFactsKind::Cleanup => Self::Cleanup(when.unwrap()),
                    ElementFactsKind::Common => Self::Common(first.unwrap(), second.unwrap()),
                    ElementFactsKind::Selected => Self::Selected(Box::new(when.unwrap()), first.unwrap(), second.unwrap()),
                    ElementFactsKind::Input => Self::Input(when.unwrap()),
                };
            }
            status
        }
    }

    crate::codec::contracts::native_codecs!([Result], ElementFacts<Result>);

    #[derive(Clone)]
    pub(crate) enum DataLayout<Proof> {
        Declared,
        Parameter { parameter: usize, stride: Value<Proof>, offset: Value<Proof> },
    }

    #[repr(u32)]
    #[derive(Clone, Copy)]
    enum DataLayoutKind { Declared, Parameter }

    #[repr(C)]
    struct DataLayoutEntry { kind: DataLayoutKind, parameter: usize }

    #[repr(C)]
    #[derive(Default)]
    struct DataLayoutFields { stride: Slot, offset: Slot }

    unsafe extern "C" {
        #[link_name = "bootstrap.contract_codec::contract_write_data_layout"]
        fn write_data_layout(output: Slot, entry: DataLayoutEntry, fields: DataLayoutFields,
            value: Write, append: unsafe extern "C" fn(Slot, *const u8, usize));
        #[link_name = "bootstrap.contract_codec::contract_read_data_layout"]
        fn read_data_layout(input: Bytes, position: *mut usize, context: Slot, fields: DataLayoutFields,
            value: Read, entry: &mut DataLayoutEntry) -> ReadStatus;
    }

    impl<Proof: Native> Native for DataLayout<Proof> {
        fn empty() -> Self { Self::Declared }

        unsafe fn write(&self, output: Slot) {
            let (entry, fields) = match self {
                Self::Declared => (
                    DataLayoutEntry { kind: DataLayoutKind::Declared, parameter: 0 },
                    DataLayoutFields::default(),
                ),
                Self::Parameter { parameter, stride, offset } => (
                    DataLayoutEntry { kind: DataLayoutKind::Parameter, parameter: *parameter },
                    DataLayoutFields {
                        stride: contracts::address(stride).cast_mut(),
                        offset: contracts::address(offset).cast_mut(),
                    },
                ),
            };
            unsafe { write_data_layout(output, entry, fields, contracts::write_value::<Value<Proof>>, contracts::append) };
        }

        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            let (input, position) = unsafe { contracts::input(context) };
            let mut stride = None::<Value<Proof>>;
            let mut offset = None::<Value<Proof>>;
            let fields = DataLayoutFields {
                stride: contracts::slot(&mut stride),
                offset: contracts::slot(&mut offset),
            };
            let mut entry = DataLayoutEntry { kind: DataLayoutKind::Declared, parameter: 0 };
            let status = unsafe { read_data_layout(input, position, context, fields,
                read_optional::<Value<Proof>>, &mut entry) };
            if status == ReadStatus::Success {
                *output = match entry.kind {
                    DataLayoutKind::Declared => Self::Declared,
                    DataLayoutKind::Parameter => Self::Parameter {
                        parameter: entry.parameter, stride: stride.unwrap(), offset: offset.unwrap(),
                    },
                };
            }
            status
        }
    }

    crate::codec::contracts::native_codecs!([Proof], DataLayout<Proof>);

    #[repr(C)]
    struct ReturnedWriter {
        value: Write,
        dataset: Write,
        owned_value: Write,
    }

    #[repr(C)]
    struct ReturnedReader {
        value: Read,
        dataset: Read,
        owned_value: Read,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.contract_codec::contract_write_returned"]
        fn write_returned(
            source: Address, output: Slot, host: ReturnedWriter,
            append: unsafe extern "C" fn(Slot, *const u8, usize),
        );
        #[link_name = "bootstrap.contract_codec::contract_read_returned"]
        fn read_returned(
            input: Bytes, position: *mut usize, context: Slot,
            output: Slot, host: ReturnedReader,
        ) -> ReadStatus;
    }

    unsafe extern "C" fn read_payload<T: Native>(context: Slot, output: Slot) -> ReadStatus {
        let mut value = Box::new(T::empty());
        let status = unsafe { T::read(context, value.as_mut()) };
        if status == ReadStatus::Success {
            unsafe { output.cast::<*mut T>().write(Box::into_raw(value)) };
        }
        status
    }

    impl<Proof: Native, Owner: Native, Place, Residency: Native, Prefixes: Native, Position> Native for Returned<Proof, Owner, Place, Residency, Prefixes, Position> {
        fn empty() -> Self { Self::Unit }

        unsafe fn write(&self, output: Slot) {
            let host = ReturnedWriter {
                value: contracts::write_value::<Value<Proof>>,
                dataset: contracts::write_value::<Data<Proof, Owner, Place, Residency, Prefixes, Position>>,
                owned_value: contracts::write_value::<OwnedValue<Proof, Owner, Place, Residency, Prefixes, Position>>,
            };
            unsafe { write_returned(contracts::address(self), output, host, contracts::append) };
        }

        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            let (input, position) = unsafe { contracts::input(context) };
            let host = ReturnedReader {
                value: read_payload::<Value<Proof>>,
                dataset: read_payload::<Data<Proof, Owner, Place, Residency, Prefixes, Position>>,
                owned_value: read_payload::<OwnedValue<Proof, Owner, Place, Residency, Prefixes, Position>>,
            };
            let mut returned = MaybeUninit::<Self>::uninit();
            let status = unsafe { read_returned(input, position, context, returned.as_mut_ptr().cast(), host) };
            if status == ReadStatus::Success {
                *output = unsafe { returned.assume_init() };
            }
            status
        }
    }

    crate::codec::contracts::native_codecs!([(Proof: Native, Owner: Native, Place, Residency: Native, Prefixes: Native, Position)],
        Returned<Proof, Owner, Place, Residency, Prefixes, Position>);

    #[derive(PartialEq, Eq)]
    #[repr(C, u32)]
    pub(crate) enum Ownership<Presence> {
        Moved = 0,
        Owned = 1,
        Borrowed = 2,
        Conditional(Presence) = 3,
    }

    #[repr(u32)]
    enum OwnershipKind { Moved = 0, Owned = 1, Borrowed = 2 }

    unsafe extern "C" {
        #[link_name = "bootstrap.contract_codec::contract_write_ownership"]
        fn write_ownership(source: Address, output: Slot, append: unsafe extern "C" fn(Slot, *const u8, usize));
        #[link_name = "bootstrap.contract_codec::contract_read_ownership"]
        fn read_ownership(input: Bytes, position: *mut usize, output: *mut OwnershipKind) -> ReadStatus;
    }

    impl<Presence> Native for Ownership<Presence> {
        fn empty() -> Self { Self::Owned }

        unsafe fn write(&self, output: Slot) {
            unsafe { write_ownership(contracts::address(self), output, contracts::append) };
        }

        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            let (input, position) = unsafe { contracts::input(context) };
            let mut kind = OwnershipKind::Owned;
            let status = unsafe { read_ownership(input, position, &mut kind) };
            if status == ReadStatus::Success {
                *output = match kind {
                    OwnershipKind::Moved => Self::Moved,
                    OwnershipKind::Owned => Self::Owned,
                    OwnershipKind::Borrowed => Self::Borrowed,
                };
            }
            status
        }
    }

    crate::codec::contracts::native_codecs!([(Presence)], Ownership<Presence>);
}

#[cfg(feature = "linker")]
pub(crate) mod element_proofs {
    use super::{Address, Bytes, Native, Read, ReadStatus, Slot, Write, append, input, slot, write_value};
    use super::borrow::storage::{OrderedEdgeTree, clone_owned_tree, edge_cursor, edge_step};
    use crate::ir::Scalar;
    use std::{
        marker::PhantomData,
        mem::{MaybeUninit, align_of, offset_of, size_of},
        ptr,
    };

    // The B table owns its ordered rows, including each initialized proof.
    #[repr(C)]
    pub(crate) struct ElementProofs<Proof> {
        records: Slot,
        root: usize,
        count: usize,
        capacity: usize,
        owned: PhantomData<Proof>,
    }

    unsafe impl<Proof: Send> Send for ElementProofs<Proof> {}
    unsafe impl<Proof: Sync> Sync for ElementProofs<Proof> {}

    impl<Proof> Default for ElementProofs<Proof> {
        fn default() -> Self {
            Self { records: ptr::null_mut(), root: 0, count: 0, capacity: 0, owned: PhantomData }
        }
    }

    #[derive(Default)]
    #[repr(C)]
    pub(crate) struct ElementProofTree {
        owner: Address,
        stride: usize,
        value: usize,
    }

    #[repr(C)]
    struct ElementProofRow<Proof> {
        binding: u64,
        proof: Proof,
    }

    #[repr(C)]
    struct ElementProofCell<Proof> {
        links: [u64; 4],
        row: ElementProofRow<Proof>,
    }

    impl ElementProofTree {
        pub(crate) fn borrowed<Proof>(owner: &ElementProofs<Proof>) -> Self {
            Self::new(ptr::from_ref(owner))
        }

        pub(crate) fn borrowed_mut<Proof>(owner: &mut ElementProofs<Proof>) -> Self {
            Self::new(ptr::from_mut(owner))
        }

        fn new<Proof>(owner: *const ElementProofs<Proof>) -> Self {
            // The B ordered tree allocates and addresses rows using its u64-aligned node layout.
            const { assert!(align_of::<ElementProofRow<Proof>>() == align_of::<u64>()) };
            Self {
                owner: owner.cast(),
                stride: size_of::<ElementProofCell<Proof>>(),
                value: offset_of!(ElementProofRow<Proof>, proof),
            }
        }
    }

    #[repr(C)]
    struct ElementProofSlot {
        row: Slot,
        created: u32,
    }

    type Visit = unsafe extern "C" fn(Slot, usize, Address);
    type Release = unsafe extern "C" fn(Slot);
    unsafe extern "C" {
        #[link_name = "bootstrap.element_proofs::element_proof_slot"]
        fn find(tree: ElementProofTree, binding: usize, create: u32) -> ElementProofSlot;
        #[link_name = "bootstrap.element_proofs::drop_element_proofs"]
        fn release(tree: ElementProofTree, drop: Release);
        #[link_name = "bootstrap.element_proofs::visit_element_proofs"]
        fn visit(tree: ElementProofTree, context: Slot, visitor: Visit);
        #[link_name = "bootstrap.element_proofs::write_element_proofs"]
        fn write(tree: ElementProofTree, output: Slot, proof: Write,
            append: unsafe extern "C" fn(Slot, *const u8, usize));
        #[link_name = "bootstrap.element_proofs::read_element_proofs"]
        fn read(tree: ElementProofTree, input: Bytes, position: *mut usize, context: Slot,
            scratch: Slot, size: usize, proof: Read, drop: Release) -> ReadStatus;
    }

    unsafe extern "C" fn release_proof<Proof>(proof: Slot) {
        unsafe { proof.cast::<Proof>().drop_in_place() };
    }

    unsafe extern "C" fn read_proof<Proof: Native>(context: Slot, scratch: Slot) -> ReadStatus {
        let mut proof = Proof::empty();
        let status = unsafe { Proof::read(context, &mut proof) };
        if status == ReadStatus::Success {
            unsafe { scratch.cast::<Proof>().write(proof) };
        }
        status
    }

    impl<Proof> ElementProofs<Proof> {
        pub(crate) fn get(&self, binding: &usize) -> Option<&Proof> {
            let row = unsafe { find(ElementProofTree::borrowed(self), *binding, 0) }.row;
            unsafe { row.cast::<ElementProofRow<Proof>>().as_ref() }.map(|row| &row.proof)
        }

        fn insert(&mut self, binding: usize, value: Proof) {
            let found = unsafe { find(ElementProofTree::borrowed_mut(self), binding, 1) };
            let row = found.row.cast::<ElementProofRow<Proof>>();
            unsafe {
                let proof = ptr::addr_of_mut!((*row).proof);
                if found.created == 0 {
                    *proof = value;
                } else {
                    proof.write(value);
                }
            }
        }

        pub(crate) unsafe fn visit(&self, context: Slot, visitor: Visit) {
            unsafe { visit(ElementProofTree::borrowed(self), context, visitor) };
        }
    }

    impl<Proof: Clone> Clone for ElementProofs<Proof> {
        fn clone(&self) -> Self {
            unsafe extern "C" fn copy_to<Proof: Clone>(out: Slot, binding: usize, proof: Address) {
                let copied = unsafe { &*proof.cast::<Proof>() }.clone();
                unsafe { &mut *out.cast::<ElementProofs<Proof>>() }.insert(binding, copied);
            }
            let mut output = Self::default();
            unsafe { self.visit(slot(&mut output), copy_to::<Proof>) };
            output
        }
    }

    impl<Proof: Native> Native for ElementProofs<Proof> {
        fn empty() -> Self { Self::default() }

        unsafe fn write(&self, output: Slot) {
            unsafe { write(ElementProofTree::borrowed(self), output, write_value::<Proof>, append) };
        }

        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            let mut scratch = MaybeUninit::<Proof>::uninit();
            let (input, position) = unsafe { input(context) };
            unsafe {
                read(ElementProofTree::borrowed_mut(output), input, position, context,
                    scratch.as_mut_ptr().cast(), size_of::<Proof>(), read_proof::<Proof>,
                    release_proof::<Proof>)
            }
        }
    }

    #[repr(C)]
    #[derive(Clone)]
    struct PrefixFieldRow<Value> {
        word: u32,
        value: Value,
    }

    #[repr(C)]
    struct PrefixFieldCell<Value> {
        links: [usize; 4],
        row: PrefixFieldRow<Value>,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.element_proofs::prefix_field_at"]
        fn prefix_field_at(tree: ElementProofTree, word: u32, create: u32) -> ElementProofSlot;
        #[link_name = "bootstrap.element_proofs::invalidate_prefix_fields"]
        fn invalidate_prefix_fields(tree: ElementProofTree, written: *const usize, count: usize,
            layout: Address, word: unsafe extern "C" fn(Address, usize) -> u32, drop: Release);
    }

    pub(crate) struct PrefixFields<Value> {
        rows: OrderedEdgeTree,
        owned: PhantomData<Value>,
    }

    unsafe impl<Value: Send> Send for PrefixFields<Value> {}
    unsafe impl<Value: Sync> Sync for PrefixFields<Value> {}

    impl<Value> Default for PrefixFields<Value> {
        fn default() -> Self {
            Self { rows: OrderedEdgeTree::default(), owned: PhantomData }
        }
    }

    impl<Value> PrefixFields<Value> {
        fn tree_for(owner: *const OrderedEdgeTree) -> ElementProofTree {
            ElementProofTree {
                owner: owner.cast(),
                stride: size_of::<PrefixFieldCell<Value>>(),
                value: offset_of!(PrefixFieldRow<Value>, value),
            }
        }

        pub(crate) fn tree(&self) -> ElementProofTree { Self::tree_for(ptr::from_ref(&self.rows)) }

        pub(crate) fn is_empty(&self) -> bool { self.rows.count == 0 }

        pub(crate) fn get(&self, word: &u32) -> Option<&Value> {
            unsafe { prefix_field_at(self.tree(), *word, 0).row.cast::<PrefixFieldRow<Value>>().as_ref() }
                .map(|row| &row.value)
        }

        pub(crate) fn field(&mut self, word: u32) -> &mut Value where Value: Default {
            let entry = unsafe { prefix_field_at(Self::tree_for(ptr::from_mut(&mut self.rows)), word, 1) };
            let row = entry.row.cast::<PrefixFieldRow<Value>>();
            if entry.created != 0 {
                unsafe { row.write(PrefixFieldRow { word, value: Value::default() }) };
            }
            unsafe { &mut (*row).value }
        }

        unsafe extern "C" fn drop_row(row: Slot) {
            unsafe { row.cast::<PrefixFieldRow<Value>>().drop_in_place() };
        }

        pub(crate) fn clear(&mut self) {
            unsafe { release(Self::tree_for(ptr::from_mut(&mut self.rows)), release_proof::<Value>) };
        }

        pub(crate) fn invalidate(&mut self, layout: &[(Scalar, u32)], written: &[usize]) {
            unsafe extern "C" fn word(layout: Address, component: usize) -> u32 {
                unsafe { (*layout.cast::<(Scalar, u32)>().add(component)).1 }
            }
            unsafe {
                invalidate_prefix_fields(Self::tree_for(ptr::from_mut(&mut self.rows)), written.as_ptr(),
                    written.len(), layout.as_ptr().cast(), word, Self::drop_row);
            }
        }

        pub(crate) fn iter(&self) -> impl Iterator<Item = (&u32, &Value)> + Clone {
            let stride = size_of::<PrefixFieldCell<Value>>();
            let mut cursor = unsafe { edge_cursor(&self.rows, stride) };
            std::iter::from_fn(move || {
                unsafe { edge_step(&self.rows, stride, &mut cursor, 0).cast::<PrefixFieldRow<Value>>().as_ref() }
                    .map(|row| (&row.word, &row.value))
            })
        }

        pub(crate) fn values_mut(&mut self) -> impl Iterator<Item = &mut Value> {
            let stride = size_of::<PrefixFieldCell<Value>>();
            let mut cursor = unsafe { edge_cursor(&self.rows, stride) };
            std::iter::from_fn(move || {
                unsafe { edge_step(&self.rows, stride, &mut cursor, 0).cast::<PrefixFieldRow<Value>>().as_mut() }
                    .map(|row| &mut row.value)
            })
        }
    }

    impl<Value: Clone> Clone for PrefixFields<Value> {
        fn clone(&self) -> Self {
            unsafe extern "C" fn clone_row<Value: Clone>(_: Address, input: Address, output: Slot) {
                unsafe { output.cast::<PrefixFieldRow<Value>>().write((&*input.cast::<PrefixFieldRow<Value>>()).clone()) };
            }
            let mut output = Self::default();
            unsafe {
                clone_owned_tree(&self.rows, &mut output.rows, size_of::<PrefixFieldCell<Value>>(),
                    ptr::null(), clone_row::<Value>);
            }
            output
        }
    }

    impl<Value> Drop for PrefixFields<Value> {
        fn drop(&mut self) { self.clear(); }
    }

    impl<Value: Default> FromIterator<(u32, Value)> for PrefixFields<Value> {
        fn from_iter<I: IntoIterator<Item = (u32, Value)>>(items: I) -> Self {
            let mut output = Self::default();
            for (word, value) in items { *output.field(word) = value; }
            output
        }
    }

    impl<Value: Native + Default> Native for PrefixFields<Value> {
        fn empty() -> Self { Self::default() }

        unsafe fn write(&self, output: Slot) {
            use crate::codec::contracts;
            unsafe extern "C" fn write_row<Value: Native>(source: Address, output: Slot) {
                let (word, value) = unsafe { *source.cast::<(&u32, &Value)>() };
                unsafe {
                    contracts::write_pair_with(contracts::address(word), contracts::address(value), output,
                        write_value::<u32>, write_value::<Value>);
                }
            }
            unsafe { contracts::write_entries(self.rows.count, self.iter(), output, write_row::<Value>) };
        }

        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            use crate::codec::contracts;
            unsafe extern "C" fn read_row<Value: Native + Default>(context: Slot, output: Slot) -> ReadStatus {
                let mut row = <(u32, Value)>::empty();
                let status = unsafe { <(u32, Value)>::read(context, &mut row) };
                if status == ReadStatus::Success {
                    *unsafe { &mut *output.cast::<PrefixFields<Value>>() }.field(row.0) = row.1;
                }
                status
            }
            unsafe { contracts::read_entries(context, slot(output), read_row::<Value>) }
        }
    }

    impl<Proof> Drop for ElementProofs<Proof> {
        fn drop(&mut self) {
            unsafe { release(ElementProofTree::borrowed_mut(self), release_proof::<Proof>) };
        }
    }
}

#[cfg(feature = "linker")]
pub(crate) trait NormalizeContract {
    fn normalize_contract(&mut self, normal: &mut crate::compiled_facts::contract::Normalizer);
}

#[cfg(feature = "linker")]
pub(crate) mod borrow {
    use super::{Address, Bytes, Native, Read, Slot, TaskProjection, Write, append, input, slot, write_value, read_value};
    use crate::{codec::ReadStatus, compiled_facts::{Selector, ValueIdentity, conditions::Condition}, ir::Ty};
    use std::sync::Arc;
    use super::NormalizeContract;
    use crate::compiled_facts::{conditions::Clause, contract::Normalizer};
    use storage::{BorrowEdgeGroup, BorrowEdgeKey, EdgeKey, EdgePayload, EdgeTree, OrderedEdgeTree};

    #[repr(u32)]
    pub(crate) enum BorrowEdgeMode { Union, Canonical }

    // B owns the retained handles. Typed callbacks borrow them for the duration
    // of the call and return one owned handle under the Clause pointer ABI.
    pub(crate) type EdgeArgument = std::mem::ManuallyDrop<Clause>;
    pub(crate) type EdgeCombine = extern "C" fn(EdgeArgument, EdgeArgument) -> Clause;
    #[repr(C)]
    pub(crate) struct BorrowEdgeClauses {
        both: EdgeCombine,
        either: EdgeCombine,
        canonical: extern "C" fn(EdgeArgument) -> Clause,
        normalized: unsafe extern "C" fn(*mut Normalizer, EdgeArgument) -> Clause,
    }

    impl BorrowEdgeClauses {
        pub(crate) const OPERATIONS: Self = Self {
            both: intersect_edge_clauses, either: join_edge_clauses,
            canonical: canonical_edge_clause, normalized: Normalizer::normalize_borrowed_clause,
        };
    }

    #[repr(C)]
    pub(crate) struct BorrowEdgeMerge {
        clauses: BorrowEdgeClauses,
        compare: unsafe extern "C" fn(*const std::ffi::c_void, *const std::ffi::c_void) -> i32,
        key: EdgeKey,
        normal: *mut Normalizer,
    }

    impl BorrowEdgeMerge {
        pub(crate) fn new<K: BorrowEdgeKey>(key: EdgeKey, normal: *mut Normalizer) -> Self {
            Self {
                clauses: BorrowEdgeClauses::OPERATIONS,
                compare: K::COMPARE, key, normal,
            }
        }
    }

    pub(crate) extern "C" fn intersect_edge_clauses(left: EdgeArgument, right: EdgeArgument) -> Clause {
        Clause::both(&left, &right)
    }

    pub(crate) extern "C" fn join_edge_clauses(left: EdgeArgument, right: EdgeArgument) -> Clause {
        Clause::either(&left, &right)
    }

    pub(crate) extern "C" fn canonical_edge_clause(clause: EdgeArgument) -> Clause { clause.canonical() }

    unsafe extern "C" {
        #[link_name = "bootstrap.borrow_storage::merge_borrow_edge"]
        pub(crate) fn merge_borrow_edge(group: BorrowEdgeGroup, key: *const std::ffi::c_void, when: &Clause,
            mode: BorrowEdgeMode, host: BorrowEdgeMerge) -> u32;
        #[link_name = "bootstrap.borrow_storage::union_borrow_edges"]
        pub(crate) fn union_borrow_edges(group: BorrowEdgeGroup, source: BorrowEdgeGroup, path: *const Clause, host: BorrowEdgeMerge);
    }

    #[derive(Default)]
    #[repr(C)]
    struct BorrowContractSpan {
        data: *mut std::ffi::c_void,
        stride: usize,
        count: usize,
    }

    impl BorrowContractSpan {
        fn field<T>(values: &mut [T], offset: usize) -> Self {
            Self {
                data: values.as_mut_ptr().cast::<u8>().wrapping_add(offset).cast(),
                stride: size_of::<T>(), count: values.len(),
            }
        }
    }

    #[derive(Default)]
    #[repr(C)]
    struct BorrowContractSource {
        origin: *mut std::ffi::c_void,
        relation: *mut std::ffi::c_void,
        first: *mut std::ffi::c_void,
        second: *mut std::ffi::c_void,
        children: [BorrowContractSpan; 3],
    }

    #[repr(C)]
    struct BorrowContractHost {
        sources: unsafe extern "C" fn(*mut std::ffi::c_void) -> *mut OrderedEdgeTree,
        project: unsafe extern "C" fn(*mut std::ffi::c_void) -> BorrowContractSource,
        origin: unsafe extern "C" fn(*mut Normalizer, *mut std::ffi::c_void),
        relation: unsafe extern "C" fn(*mut Normalizer, *mut std::ffi::c_void),
        release_key: unsafe extern "C" fn(*mut std::ffi::c_void),
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.borrow_storage::normalize_borrow_contract"]
        fn normalize_borrow_contract(
            owner: *mut std::ffi::c_void, stride: usize, condition: usize,
            host: BorrowContractHost, merge: BorrowEdgeMerge,
        );
    }

    type CompiledSource<B, O, R, M, P> =
        Source<B, O, R, super::task_guard::Guard<B, M, P>, TaskCompletion<B>>;

    pub(crate) trait CompiledSources<S: BorrowEdgeKey> {
        fn compiled_sources(&mut self) -> &mut EdgeTree<S>;
    }

    pub(crate) fn normalize_public_borrow<B, O, R, M, P>(borrow: &mut B, normal: &mut Normalizer)
    where
        B: CompiledSources<CompiledSource<B, O, R, M, P>>,
        O: Clone + NormalizeContract,
        R: Clone + NormalizeContract,
        CompiledSource<B, O, R, M, P>: BorrowEdgeKey,
    {
        let merge = BorrowEdgeMerge::new::<CompiledSource<B, O, R, M, P>>(
            <CompiledSource<B, O, R, M, P> as BorrowEdgeKey>::MOVE, normal,
        );
        let host = BorrowContractHost {
            sources: contract_sources::<B, CompiledSource<B, O, R, M, P>>,
            project: contract_source::<B, O, R, M, P>,
            origin: normalize_field::<O>,
            relation: normalize_field::<R>,
            release_key: storage::drop_edge_key::<CompiledSource<B, O, R, M, P>>,
        };
        unsafe {
            normalize_borrow_contract(
                std::ptr::from_mut(borrow).cast(), EdgeTree::<CompiledSource<B, O, R, M, P>>::STRIDE,
                std::mem::offset_of!(EdgePayload<CompiledSource<B, O, R, M, P>>, when),
                host, merge,
            )
        };
    }

    unsafe extern "C" fn normalize_field<T: NormalizeContract>(normal: *mut Normalizer, value: Slot) {
        unsafe { &mut *value.cast::<T>() }.normalize_contract(unsafe { &mut *normal });
    }

    unsafe extern "C" fn contract_sources<B: CompiledSources<S>, S: BorrowEdgeKey>(owner: Slot) -> *mut OrderedEdgeTree {
        let borrow = unsafe { &mut *owner.cast::<B>() };
        std::ptr::from_mut(&mut borrow.compiled_sources().tree)
    }

    unsafe extern "C" fn contract_source<B, O: Clone, R: Clone, M, P>(row: Slot) -> BorrowContractSource {
        let source = unsafe { &mut *row.cast::<CompiledSource<B, O, R, M, P>>() };
        match source {
            Source::Position(origin) | Source::Contents { origin, .. } => BorrowContractSource {
                origin: std::ptr::from_mut(Arc::make_mut(origin)).cast(), ..Default::default()
            },
            Source::Relation(graph, _) => BorrowContractSource {
                relation: std::ptr::from_mut(Arc::make_mut(graph)).cast(), ..Default::default()
            },
            Source::Element { parent, .. } | Source::Projection { parent, .. }
            | Source::TaskOutput { task: parent, .. } => BorrowContractSource {
                first: std::ptr::from_mut(parent.as_mut()).cast(), ..Default::default()
            },
            Source::Task { captures, outputs, initialized, guards, completions } => BorrowContractSource {
                first: std::ptr::from_mut(captures.as_mut()).cast(),
                second: std::ptr::from_mut(initialized.as_mut()).cast(),
                children: [
                    BorrowContractSpan::field(outputs, 0),
                    BorrowContractSpan::field(guards, std::mem::offset_of!(super::task_guard::Guard<B, M, P>, target)),
                    BorrowContractSpan::field(completions, std::mem::offset_of!(TaskCompletion<B>, task)),
                ],
                ..Default::default()
            },
            _ => BorrowContractSource::default(),
        }
    }

    pub(crate) mod storage {
        use crate::compiled_facts::conditions::Clause;
        use std::mem::{align_of, size_of};

        // Blink owns the ordered rows, cursor state, and retained path condition in each row.
        #[repr(C)]
        #[derive(Default)]
        pub(crate) struct OrderedEdgeTree {
            records: *mut std::ffi::c_void,
            root: usize,
            pub(crate) count: usize,
            capacity: usize,
        }

        #[repr(C)]
        pub(crate) struct EdgePayload<K> {
            pub(crate) key: K,
            pub(crate) when: Clause,
        }

        #[repr(C)]
        struct EdgeCell<K> {
            links: [usize; 4],
            entry: EdgePayload<K>,
        }

        #[repr(C)]
        struct EdgePlace {
            entry: *mut std::ffi::c_void,
            parent: usize,
            order: i32,
        }

        #[repr(C)]
        #[derive(Clone, Default)]
        pub(crate) struct EdgeCursor {
            front: usize,
            back: usize,
        }

        unsafe extern "C" {
            #[link_name = "bootstrap.ordered_tree::ordered_tree_seek"]
            fn seek_edge(tree: &OrderedEdgeTree, stride: usize, key: *const std::ffi::c_void,
                compare: unsafe extern "C" fn(*const std::ffi::c_void, *const std::ffi::c_void) -> i32) -> EdgePlace;
            #[link_name = "bootstrap.ordered_tree::ordered_tree_insert_slot"]
            fn insert_edge_slot(tree: &mut OrderedEdgeTree, stride: usize, parent: usize, order: i32) -> *mut std::ffi::c_void;
            #[link_name = "bootstrap.ordered_tree::ordered_tree_retain_owned"]
            fn retain_edges(tree: &mut OrderedEdgeTree, stride: usize, context: *mut std::ffi::c_void,
                keep: unsafe extern "C" fn(*mut std::ffi::c_void, *mut std::ffi::c_void) -> u32);
            #[link_name = "bootstrap.ordered_tree::ordered_tree_clone_owned"]
            pub(crate) fn clone_owned_tree(tree: &OrderedEdgeTree, output: &mut OrderedEdgeTree, stride: usize, context: *const std::ffi::c_void,
                clone: unsafe extern "C" fn(*const std::ffi::c_void, *const std::ffi::c_void, *mut std::ffi::c_void));
            #[link_name = "bootstrap.ordered_tree::ordered_tree_cursor"]
            pub(crate) fn edge_cursor(tree: &OrderedEdgeTree, stride: usize) -> EdgeCursor;
            #[link_name = "bootstrap.ordered_tree::ordered_tree_step"]
            pub(crate) fn edge_step(tree: &OrderedEdgeTree, stride: usize, cursor: &mut EdgeCursor, reverse: u32) -> *mut std::ffi::c_void;
            #[link_name = "bootstrap.ordered_tree::ordered_tree_compare"]
            fn compare_edge_trees(
                left: &OrderedEdgeTree, right: &OrderedEdgeTree, stride: usize,
                compare: unsafe extern "C" fn(*const std::ffi::c_void, *const std::ffi::c_void) -> i32,
            ) -> i32;
            #[link_name = "bootstrap.borrow_storage::clone_borrow_edge_tree"]
            fn clone_borrow_edge_tree(source: BorrowEdgeGroup, output: &mut OrderedEdgeTree, copy: Option<EdgeKey>);
            #[link_name = "bootstrap.borrow_storage::release_borrow_edge_payload"]
            fn release_borrow_edge_payload(entry: *mut std::ffi::c_void, condition: usize, drop: Option<DropEdgeKey>);
            #[link_name = "bootstrap.borrow_storage::take_borrow_edge"]
            fn take_borrow_edge(group: BorrowEdgeGroup, entry: *mut std::ffi::c_void, drop: Option<DropEdgeKey>)
                -> Option<Clause>;
            #[link_name = "bootstrap.borrow_storage::release_borrow_edge_tree"]
            fn release_borrow_edge_tree(group: BorrowEdgeGroup, drop: Option<DropEdgeKey>);
            #[link_name = "bootstrap.borrow_storage::release_borrow_edge_tail"]
            fn release_borrow_edge_tail(group: BorrowEdgeGroup, cursor: &mut EdgeCursor, drop: Option<DropEdgeKey>);
        }

        #[repr(transparent)]
        pub(crate) struct EdgeTree<K: BorrowEdgeKey> {
            pub(crate) tree: OrderedEdgeTree,
            entries: std::marker::PhantomData<EdgePayload<K>>,
        }

        // The heap rows are owned and accessed under the same borrows as the Rust payloads.
        unsafe impl<K: BorrowEdgeKey + Send> Send for EdgeTree<K> {}
        unsafe impl<K: BorrowEdgeKey + Sync> Sync for EdgeTree<K> {}

        impl<K: BorrowEdgeKey> EdgeTree<K> {
            pub(crate) const STRIDE: usize = {
                // The B rows come from the Windows x64 heap after four 64-bit links.
                assert!(align_of::<EdgePayload<K>>() <= 16);
                assert!(std::mem::offset_of!(EdgeCell<K>, entry) == 32);
                size_of::<EdgeCell<K>>()
            };

            pub(crate) fn new() -> Self { Self { tree: OrderedEdgeTree::default(), entries: std::marker::PhantomData } }

            pub(crate) fn len(&self) -> usize { self.tree.count }
            pub(crate) fn is_empty(&self) -> bool { self.len() == 0 }

            const CONDITION: usize = std::mem::offset_of!(EdgePayload<K>, when);

            pub(crate) fn group(&self) -> BorrowEdgeGroup {
                BorrowEdgeGroup { tree: &self.tree, stride: Self::STRIDE, condition: Self::CONDITION }
            }

            pub(crate) fn writable_group(&mut self) -> BorrowEdgeGroup { Self::group_mut(&mut self.tree) }

            fn group_mut(tree: &mut OrderedEdgeTree) -> BorrowEdgeGroup {
                BorrowEdgeGroup { tree: std::ptr::from_mut(tree), stride: Self::STRIDE, condition: Self::CONDITION }
            }

            unsafe extern "C" fn compare_rows(left: *const std::ffi::c_void, right: *const std::ffi::c_void) -> i32 {
                let left = unsafe { &*left.cast::<EdgePayload<K>>() };
                let right = unsafe { &*right.cast::<EdgePayload<K>>() };
                left.key.cmp(&right.key).then_with(|| left.when.cmp(&right.when)) as i32
            }

            unsafe extern "C" fn equal_rows(left: *const std::ffi::c_void, right: *const std::ffi::c_void) -> i32 {
                let left = unsafe { &*left.cast::<EdgePayload<K>>() };
                let right = unsafe { &*right.cast::<EdgePayload<K>>() };
                i32::from(left.key != right.key || left.when != right.when)
            }

            fn compare_with(
                &self, other: &Self, compare: unsafe extern "C" fn(*const std::ffi::c_void, *const std::ffi::c_void) -> i32,
            ) -> i32 {
                unsafe { compare_edge_trees(&self.tree, &other.tree, Self::STRIDE, compare) }
            }

            fn seek(&self, key: &K) -> EdgePlace {
                unsafe { seek_edge(&self.tree, Self::STRIDE, std::ptr::from_ref(key).cast(), K::COMPARE) }
            }

            pub(crate) fn get(&self, key: &K) -> Option<&Clause> {
                let place = self.seek(key);
                unsafe { place.entry.cast::<EdgePayload<K>>().as_ref() }.map(|entry| &entry.when)
            }

            pub(crate) fn contains_key(&self, key: &K) -> bool { self.get(key).is_some() }

            pub(crate) fn insert_with(&mut self, key: K, value: impl FnOnce(Option<&Clause>) -> Clause) {
                let place = self.seek(&key);
                if let Some(entry) = unsafe { place.entry.cast::<EdgePayload<K>>().as_mut() } {
                    entry.when = value(Some(&entry.when));
                } else {
                    let entry = EdgePayload { key, when: value(None) };
                    // Publish and initialize the new slot without invoking another operation in between.
                    let slot = unsafe { insert_edge_slot(&mut self.tree, Self::STRIDE, place.parent, place.order) };
                    unsafe { slot.cast::<EdgePayload<K>>().write(entry) };
                }
            }

            pub(crate) fn remove(&mut self, key: &K) -> Option<Clause> {
                let place = self.seek(key);
                unsafe { take_borrow_edge(Self::group_mut(&mut self.tree), place.entry, K::DROP) }
            }

            pub(crate) fn retain<F: FnMut(&K, &Clause) -> bool>(&mut self, mut keep: F) {
                unsafe extern "C" fn filter<K: BorrowEdgeKey, F: FnMut(&K, &Clause) -> bool>(
                    context: *mut std::ffi::c_void, slot: *mut std::ffi::c_void,
                ) -> u32 {
                    let keep = unsafe { &mut *context.cast::<F>() };
                    let entry = slot.cast::<EdgePayload<K>>();
                    let keep = unsafe { keep(&(*entry).key, &(*entry).when) };
                    if !keep {
                        unsafe { release_borrow_edge_payload(slot, EdgeTree::<K>::CONDITION, K::DROP) };
                    }
                    u32::from(keep)
                }
                unsafe { retain_edges(&mut self.tree, Self::STRIDE, std::ptr::from_mut(&mut keep).cast(), filter::<K, F>) }
            }

            pub(crate) fn iter(&self) -> EdgeEntries<'_, K> {
                EdgeEntries { tree: self, walk: EdgeWalk::new::<K>(&self.tree) }
            }

            pub(crate) fn keys(&self) -> impl DoubleEndedIterator<Item = &K> + ExactSizeIterator {
                self.iter().map(|(key, _)| key)
            }

            pub(crate) fn values(&self) -> impl DoubleEndedIterator<Item = &Clause> + ExactSizeIterator {
                self.iter().map(|(_, when)| when)
            }

            pub(crate) fn values_mut(&mut self) -> impl Iterator<Item = &mut Clause> {
                let mut walk = EdgeWalk::new::<K>(&self.tree);
                // The cursor visits each owned row once. It only reads tree links.
                std::iter::from_fn(move || unsafe { walk.next::<K>(&self.tree, false).as_mut() }.map(|entry| &mut entry.when))
            }

            pub(crate) fn take_entries(&mut self) -> IntoEdgeEntries<K> {
                let tree = std::mem::take(&mut self.tree);
                let walk = EdgeWalk::new::<K>(&tree);
                IntoEdgeEntries { tree, walk, entries: std::marker::PhantomData }
            }
        }

        impl<K: BorrowEdgeKey> Clone for EdgeTree<K> {
            fn clone(&self) -> Self {
                let mut output = Self::new();
                unsafe { clone_borrow_edge_tree(self.group(), &mut output.tree, K::OWNED_COPY) };
                output
            }
        }

        impl<K: BorrowEdgeKey> Drop for EdgeTree<K> {
            fn drop(&mut self) {
                if !self.tree.records.is_null() {
                    unsafe { release_borrow_edge_tree(Self::group_mut(&mut self.tree), K::DROP) };
                }
            }
        }

        impl<K: BorrowEdgeKey> PartialEq for EdgeTree<K> {
            fn eq(&self, other: &Self) -> bool {
                self.len() == other.len() && self.compare_with(other, Self::equal_rows) == 0
            }
        }
        impl<K: BorrowEdgeKey> Eq for EdgeTree<K> {}
        impl<K: BorrowEdgeKey> PartialOrd for EdgeTree<K> {
            fn partial_cmp(&self, other: &Self) -> Option<std::cmp::Ordering> { Some(self.cmp(other)) }
        }
        impl<K: BorrowEdgeKey> Ord for EdgeTree<K> {
            fn cmp(&self, other: &Self) -> std::cmp::Ordering {
                self.compare_with(other, Self::compare_rows).cmp(&0)
            }
        }

        struct EdgeWalk {
            cursor: EdgeCursor,
            remaining: usize,
        }

        impl EdgeWalk {
            fn new<K: BorrowEdgeKey>(tree: &OrderedEdgeTree) -> Self {
                let cursor = if tree.count == 0 { EdgeCursor::default() } else { unsafe { edge_cursor(tree, EdgeTree::<K>::STRIDE) } };
                Self { cursor, remaining: tree.count }
            }

            fn next<K: BorrowEdgeKey>(&mut self, tree: &OrderedEdgeTree, reverse: bool) -> *mut EdgePayload<K> {
                if self.remaining == 0 { return std::ptr::null_mut(); }
                self.remaining -= 1;
                unsafe { edge_step(tree, EdgeTree::<K>::STRIDE, &mut self.cursor, u32::from(reverse)).cast() }
            }
        }

        pub(crate) struct EdgeEntries<'a, K: BorrowEdgeKey> {
            tree: &'a EdgeTree<K>,
            walk: EdgeWalk,
        }

        impl<'a, K: BorrowEdgeKey> Iterator for EdgeEntries<'a, K> {
            type Item = (&'a K, &'a Clause);
            fn next(&mut self) -> Option<Self::Item> {
                unsafe { self.walk.next::<K>(&self.tree.tree, false).as_ref() }.map(|entry| (&entry.key, &entry.when))
            }
            fn size_hint(&self) -> (usize, Option<usize>) { (self.walk.remaining, Some(self.walk.remaining)) }
        }
        impl<K: BorrowEdgeKey> DoubleEndedIterator for EdgeEntries<'_, K> {
            fn next_back(&mut self) -> Option<Self::Item> {
                unsafe { self.walk.next::<K>(&self.tree.tree, true).as_ref() }.map(|entry| (&entry.key, &entry.when))
            }
        }
        impl<K: BorrowEdgeKey> ExactSizeIterator for EdgeEntries<'_, K> {}

        pub(crate) struct IntoEdgeEntries<K: BorrowEdgeKey> {
            tree: OrderedEdgeTree,
            walk: EdgeWalk,
            entries: std::marker::PhantomData<EdgePayload<K>>,
        }
        impl<K: BorrowEdgeKey> IntoEdgeEntries<K> {
            fn step(&mut self, reverse: bool) -> Option<(K, Clause)> {
                let slot = std::ptr::NonNull::new(self.walk.next::<K>(&self.tree, reverse))?;
                let entry = unsafe { slot.as_ptr().read() };
                Some((entry.key, entry.when))
            }
        }
        impl<K: BorrowEdgeKey> Iterator for IntoEdgeEntries<K> {
            type Item = (K, Clause);
            fn next(&mut self) -> Option<Self::Item> { self.step(false) }
            fn size_hint(&self) -> (usize, Option<usize>) { (self.walk.remaining, Some(self.walk.remaining)) }
        }
        impl<K: BorrowEdgeKey> DoubleEndedIterator for IntoEdgeEntries<K> {
            fn next_back(&mut self) -> Option<Self::Item> { self.step(true) }
        }
        impl<K: BorrowEdgeKey> ExactSizeIterator for IntoEdgeEntries<K> {}
        impl<K: BorrowEdgeKey> Drop for IntoEdgeEntries<K> {
            fn drop(&mut self) {
                if !self.tree.records.is_null() {
                    let group = EdgeTree::<K>::group_mut(&mut self.tree);
                    unsafe { release_borrow_edge_tail(group, &mut self.walk.cursor, K::DROP) };
                }
            }
        }

        impl<K: BorrowEdgeKey> FromIterator<(K, Clause)> for EdgeTree<K> {
            fn from_iter<I: IntoIterator<Item = (K, Clause)>>(entries: I) -> Self {
                let mut output = Self::new();
                for (key, value) in entries { output.insert_with(key, |_| value); }
                output
            }
        }
        impl<'a, K: BorrowEdgeKey> IntoIterator for &'a EdgeTree<K> {
            type Item = (&'a K, &'a Clause);
            type IntoIter = EdgeEntries<'a, K>;
            fn into_iter(self) -> Self::IntoIter { self.iter() }
        }
        impl<K: BorrowEdgeKey> IntoIterator for EdgeTree<K> {
            type Item = (K, Clause);
            type IntoIter = IntoEdgeEntries<K>;
            fn into_iter(mut self) -> Self::IntoIter { self.take_entries() }
        }

        #[repr(C)]
        pub(crate) struct BorrowEdgeGroup {
            tree: *const OrderedEdgeTree,
            stride: usize,
            condition: usize,
        }

        impl BorrowEdgeGroup {
            pub(crate) fn traversal(&self) -> (*const std::ffi::c_void, usize) {
                (self.tree.cast(), self.stride)
            }

            pub(crate) fn condition_offset(&self) -> usize {
                self.condition
            }
        }

        pub(crate) type EdgeKey = unsafe extern "C" fn(*const std::ffi::c_void, *mut std::ffi::c_void);
        pub(crate) type CompareEdgeKey = unsafe extern "C" fn(*const std::ffi::c_void, *const std::ffi::c_void) -> i32;
        pub(crate) type DropEdgeKey = unsafe extern "C" fn(*mut std::ffi::c_void);

        // Only keys that may be copied as bytes and require no destruction omit ownership callbacks.
        pub(crate) unsafe trait BorrowEdgeKey: Ord + Clone {
            const COMPARE: CompareEdgeKey = compare_edge_key::<Self>;
            const CLONE: EdgeKey = clone_edge_key::<Self>;
            const MOVE: EdgeKey = move_edge_key::<Self>;
            const OWNED_COPY: Option<EdgeKey> = Some(Self::CLONE);
            const DROP: Option<DropEdgeKey> = Some(drop_edge_key::<Self>);
        }

        unsafe extern "C" fn compare_edge_key<K: Ord>(left: *const std::ffi::c_void, right: *const std::ffi::c_void) -> i32 {
            unsafe { (&*left.cast::<K>()).cmp(&*right.cast::<K>()) as i32 }
        }

        pub(crate) unsafe extern "C" fn move_edge_key<K>(input: *const std::ffi::c_void, slot: *mut std::ffi::c_void) {
            unsafe { slot.cast::<K>().write(input.cast::<K>().read()) };
        }

        pub(crate) unsafe extern "C" fn drop_edge_key<K>(input: *mut std::ffi::c_void) {
            unsafe { input.cast::<K>().drop_in_place() };
        }

        pub(crate) unsafe extern "C" fn clone_edge_key<K: Clone>(input: *const std::ffi::c_void, slot: *mut std::ffi::c_void) {
            unsafe { slot.cast::<K>().write((&*input.cast::<K>()).clone()) };
        }

    }

    pub(crate) trait PublishedRelation: Native + Ord {
        fn publish_from(graph: &Arc<Self>, root: usize) -> (Arc<Self>, usize);
        fn has_root(&self, root: usize) -> bool;
    }

    #[derive(Clone,PartialEq,Eq)]
    pub(crate) struct TaskCompletion<Borrow> {
        pub(crate) offset:u32,
        pub(crate) result:Ty,
        pub(crate) layout:Ty,
        pub(crate) task:Borrow,
        pub(crate) parent:Option<(usize,usize)>,
    }

    impl<Borrow: Ord> Ord for TaskCompletion<Borrow> {
        fn cmp(&self,other:&Self)->std::cmp::Ordering {
            use crate::codec::Encode;
            self.offset.cmp(&other.offset)
                .then_with(||self.result.bytes().cmp(&other.result.bytes()))
                .then_with(||self.layout.bytes().cmp(&other.layout.bytes()))
                .then_with(||self.task.cmp(&other.task))
                .then_with(||self.parent.cmp(&other.parent))
        }
    }
    impl<Borrow: Ord> PartialOrd for TaskCompletion<Borrow> {
        fn partial_cmp(&self,other:&Self)->Option<std::cmp::Ordering>{Some(self.cmp(other))}
    }

    #[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
    pub(crate) enum Source<Borrow, Origin, Relation, Guard, Completion> {
        Data(ValueIdentity),
        Element { parent:Box<Borrow>, fields:Vec<usize>, index:Option<Selector> },
        Projection { parent:Box<Borrow>, fields:Vec<usize> },
        Parameter(ValueIdentity,Vec<Option<Selector>>),
        Unresolved,
        // 实际变体分支在此槽没有view；区别于尚未知的来源。
        Inactive,
        // Explicit CPU address producers with no Blink data owner.
        External,
        Position(Arc<Origin>),
        // The address value held by one input storage component, not its location owner.
        Contents { origin:Arc<Origin>, word:u32 },
        Relation(Arc<Relation>,usize),
        Task { captures:Box<Borrow>, outputs:Vec<Borrow>, initialized:Box<Borrow>, guards:Vec<Guard>, completions:Vec<Completion> },
        TaskOutput { task:Box<Borrow>, projection:TaskProjection },
    }

    impl<Borrow: Native> crate::codec::Encode for TaskCompletion<Borrow> {
        fn encode(&self, writer: &mut crate::codec::Writer) { super::encode(self, writer); }
    }
    impl<Borrow: Native> crate::codec::Decode for TaskCompletion<Borrow> {
        fn decode(reader: &mut crate::codec::Reader<'_>) -> crate::codec::Result<Self> { super::decode(reader) }
    }

    impl<Borrow: Native, Origin: Native + Clone, Relation: PublishedRelation, Guard: Native, Completion: Native> crate::codec::Encode for Source<Borrow, Origin, Relation, Guard, Completion> {
        fn encode(&self, writer: &mut crate::codec::Writer) { super::encode(self, writer); }
    }
    impl<Borrow: Native, Origin: Native + Clone, Relation: PublishedRelation, Guard: Native, Completion: Native> crate::codec::Decode for Source<Borrow, Origin, Relation, Guard, Completion> {
        fn decode(reader: &mut crate::codec::Reader<'_>) -> crate::codec::Result<Self> { super::decode(reader) }
    }

    const _: () = {
        use crate::codec::ReadStatus;
        use crate::codec::contracts::{
            self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
        };
        #[repr(C)]
        struct Fields {
            offset: Slot,
            result: Slot,
            layout: Slot,
            task: Slot,
            parent: Slot,
        }
        #[repr(C)]
        struct Writer {
            offset: WriteCallback,
            result: WriteCallback,
            layout: WriteCallback,
            task: WriteCallback,
            parent: WriteCallback,
        }
        #[repr(C)]
        struct Reader {
            offset: ReadCallback,
            result: ReadCallback,
            layout: ReadCallback,
            task: ReadCallback,
            parent: ReadCallback,
        }
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_write_task_completion"]
            fn write(output: Slot, fields: Fields, host: Writer);
            #[link_name = "bootstrap.contract_codec::contract_read_task_completion"]
            fn read(context: Slot, fields: Fields, host: Reader) -> ReadStatus;
        }
        impl<Borrow: Native> Native for TaskCompletion<Borrow> {
            fn empty() -> Self {
                Self {
                    offset: <u32 as Native>::empty(),
                    result: <Ty as Native>::empty(),
                    layout: <Ty as Native>::empty(),
                    task: <Borrow as Native>::empty(),
                    parent: <Option<(usize, usize)> as Native>::empty(),
                }
            }
            unsafe fn write(&self, output: Slot) {
                unsafe {
                    write(
                        output,
                        Fields {
                            offset: contracts::address(&self.offset).cast_mut(),
                            result: contracts::address(&self.result).cast_mut(),
                            layout: contracts::address(&self.layout).cast_mut(),
                            task: contracts::address(&self.task).cast_mut(),
                            parent: contracts::address(&self.parent).cast_mut(),
                        },
                        Writer {
                            offset: contracts::write_value::<u32>,
                            result: contracts::write_value::<Ty>,
                            layout: contracts::write_value::<Ty>,
                            task: contracts::write_value::<Borrow>,
                            parent: contracts::write_value::<Option<(usize, usize)>>,
                        },
                    )
                }
            }
            unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                let status = unsafe {
                    read(
                        context,
                        Fields {
                            offset: contracts::slot(&mut output.offset),
                            result: contracts::slot(&mut output.result),
                            layout: contracts::slot(&mut output.layout),
                            task: contracts::slot(&mut output.task),
                            parent: contracts::slot(&mut output.parent),
                        },
                        Reader {
                            offset: contracts::read_value::<u32>,
                            result: contracts::read_value::<Ty>,
                            layout: contracts::read_value::<Ty>,
                            task: contracts::read_value::<Borrow>,
                            parent: contracts::read_value::<Option<(usize, usize)>>,
                        },
                    )
                };
                if status != ReadStatus::Success {
                    return status;
                }
                ReadStatus::Success
            }
        }
    };

    const _: () = {
        use crate::codec::ReadStatus;
        use crate::codec::contracts::{
            self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
        };
        #[repr(C)]
        struct Reader {
            data: ReadCallback,
            parameter: ReadCallback,
            unresolved: ReadCallback,
            inactive: ReadCallback,
            external: ReadCallback,
            position: ReadCallback,
            element: ReadCallback,
            projection: ReadCallback,
            contents: ReadCallback,
            relation: unsafe extern "C" fn(Slot) -> DecodedRelation,
            task: ReadCallback,
            task_output: ReadCallback,
            relation_reference: unsafe extern "C" fn(Slot, contracts::Address, usize) -> ReadStatus,
        }
        unsafe extern "C" fn build_data<Borrow: Native, Origin: Native + Clone, Relation: PublishedRelation, Guard: Native, Completion: Native>(context: Slot, destination: Slot) -> ReadStatus {
            let mut id = <ValueIdentity as Native>::empty();
            #[repr(C)]
            struct Fields {
                id: Slot,
            }
            #[repr(C)]
            struct Host {
                id: ReadCallback,
            }
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_read_borrow_source_data"]
                fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
            }
            let status = unsafe {
                payload(
                    context,
                    Fields {
                        id: contracts::slot(&mut id),
                    },
                    Host {
                        id: contracts::read_value::<ValueIdentity>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            unsafe {
                *destination.cast::<Source<Borrow, Origin, Relation, Guard, Completion>>() = Source::Data(id);
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn build_parameter<Borrow: Native, Origin: Native + Clone, Relation: PublishedRelation, Guard: Native, Completion: Native>(context: Slot, destination: Slot) -> ReadStatus {
            let mut id = <ValueIdentity as Native>::empty();
            let mut indices = <Vec<Option<Selector>> as Native>::empty();
            #[repr(C)]
            struct Fields {
                id: Slot,
                indices: Slot,
            }
            #[repr(C)]
            struct Host {
                id: ReadCallback,
                indices: ReadCallback,
            }
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_read_borrow_source_parameter"]
                fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
            }
            let status = unsafe {
                payload(
                    context,
                    Fields {
                        id: contracts::slot(&mut id),
                        indices: contracts::slot(&mut indices),
                    },
                    Host {
                        id: contracts::read_value::<ValueIdentity>,
                        indices: contracts::read_value::<Vec<Option<Selector>>>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            unsafe {
                *destination.cast::<Source<Borrow, Origin, Relation, Guard, Completion>>() = Source::Parameter(id, indices);
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn build_unresolved<Borrow: Native, Origin: Native + Clone, Relation: PublishedRelation, Guard: Native, Completion: Native>(_context: Slot, destination: Slot) -> ReadStatus {
            unsafe {
                *destination.cast::<Source<Borrow, Origin, Relation, Guard, Completion>>() = Source::Unresolved;
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn build_inactive<Borrow: Native, Origin: Native + Clone, Relation: PublishedRelation, Guard: Native, Completion: Native>(_context: Slot, destination: Slot) -> ReadStatus {
            unsafe {
                *destination.cast::<Source<Borrow, Origin, Relation, Guard, Completion>>() = Source::Inactive;
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn build_external<Borrow: Native, Origin: Native + Clone, Relation: PublishedRelation, Guard: Native, Completion: Native>(_context: Slot, destination: Slot) -> ReadStatus {
            unsafe {
                *destination.cast::<Source<Borrow, Origin, Relation, Guard, Completion>>() = Source::External;
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn build_position<Borrow: Native, Origin: Native + Clone, Relation: PublishedRelation, Guard: Native, Completion: Native>(context: Slot, destination: Slot) -> ReadStatus {
            let mut origin = <Arc<Origin> as Native>::empty();
            #[repr(C)]
            struct Fields {
                origin: Slot,
            }
            #[repr(C)]
            struct Host {
                origin: ReadCallback,
            }
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_read_borrow_source_position"]
                fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
            }
            let status = unsafe {
                payload(
                    context,
                    Fields {
                        origin: contracts::slot(&mut origin),
                    },
                    Host {
                        origin: contracts::read_value::<Arc<Origin>>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            unsafe {
                *destination.cast::<Source<Borrow, Origin, Relation, Guard, Completion>>() = Source::Position(origin);
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn build_element<Borrow: Native, Origin: Native + Clone, Relation: PublishedRelation, Guard: Native, Completion: Native>(context: Slot, destination: Slot) -> ReadStatus {
            let mut parent = <Box<Borrow> as Native>::empty();
            let mut fields = <Vec<usize> as Native>::empty();
            let mut index = <Option<Selector> as Native>::empty();
            #[repr(C)]
            struct Fields {
                parent: Slot,
                fields: Slot,
                index: Slot,
            }
            #[repr(C)]
            struct Host {
                parent: ReadCallback,
                fields: ReadCallback,
                index: ReadCallback,
            }
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_read_borrow_source_element"]
                fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
            }
            let status = unsafe {
                payload(
                    context,
                    Fields {
                        parent: contracts::slot(&mut parent),
                        fields: contracts::slot(&mut fields),
                        index: contracts::slot(&mut index),
                    },
                    Host {
                        parent: contracts::read_value::<Box<Borrow>>,
                        fields: contracts::read_value::<Vec<usize>>,
                        index: contracts::read_value::<Option<Selector>>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            unsafe {
                *destination.cast::<Source<Borrow, Origin, Relation, Guard, Completion>>() = Source::Element {
                    parent,
                    fields,
                    index,
                };
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn build_projection<Borrow: Native, Origin: Native + Clone, Relation: PublishedRelation, Guard: Native, Completion: Native>(context: Slot, destination: Slot) -> ReadStatus {
            let mut parent = <Box<Borrow> as Native>::empty();
            let mut fields = <Vec<usize> as Native>::empty();
            #[repr(C)]
            struct Fields {
                parent: Slot,
                fields: Slot,
            }
            #[repr(C)]
            struct Host {
                parent: ReadCallback,
                fields: ReadCallback,
            }
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_read_borrow_source_projection"]
                fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
            }
            let status = unsafe {
                payload(
                    context,
                    Fields {
                        parent: contracts::slot(&mut parent),
                        fields: contracts::slot(&mut fields),
                    },
                    Host {
                        parent: contracts::read_value::<Box<Borrow>>,
                        fields: contracts::read_value::<Vec<usize>>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            unsafe {
                *destination.cast::<Source<Borrow, Origin, Relation, Guard, Completion>>() = Source::Projection { parent, fields };
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn build_contents<Borrow: Native, Origin: Native + Clone, Relation: PublishedRelation, Guard: Native, Completion: Native>(context: Slot, destination: Slot) -> ReadStatus {
            let mut origin = <Arc<Origin> as Native>::empty();
            let mut word = <u32 as Native>::empty();
            #[repr(C)]
            struct Fields {
                origin: Slot,
                word: Slot,
            }
            #[repr(C)]
            struct Host {
                origin: ReadCallback,
                word: ReadCallback,
            }
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_read_borrow_source_contents"]
                fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
            }
            let status = unsafe {
                payload(
                    context,
                    Fields {
                        origin: contracts::slot(&mut origin),
                        word: contracts::slot(&mut word),
                    },
                    Host {
                        origin: contracts::read_value::<Arc<Origin>>,
                        word: contracts::read_value::<u32>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            unsafe {
                *destination.cast::<Source<Borrow, Origin, Relation, Guard, Completion>>() = Source::Contents { origin, word };
            }
            ReadStatus::Success
        }
        #[repr(C)]
        struct DecodedRelation {
            status: ReadStatus,
            graph: contracts::Address,
        }

        unsafe extern "C" fn build_relation<Borrow: Native, Origin: Native + Clone, Relation: PublishedRelation, Guard: Native, Completion: Native>(context: Slot) -> DecodedRelation {
            let mut graph = <Relation as Native>::empty();
            let status = unsafe { <Relation as Native>::read(context, &mut graph) };
            if status != ReadStatus::Success { return DecodedRelation { status, graph: std::ptr::null() }; }
            DecodedRelation { status, graph: Arc::into_raw(Arc::new(graph)).cast() }
        }

        unsafe extern "C" fn build_relation_reference<Borrow: Native, Origin: Native + Clone, Relation: PublishedRelation, Guard: Native, Completion: Native>(destination: Slot, graph: contracts::Address, root: usize) -> ReadStatus {
            let graph = graph.cast::<Relation>();
            if !unsafe { (&*graph).has_root(root) } { return ReadStatus::ContractBorrowSource; }
            unsafe {
                Arc::increment_strong_count(graph);
                *destination.cast::<Source<Borrow, Origin, Relation, Guard, Completion>>() = Source::Relation(Arc::from_raw(graph), root);
            }
            ReadStatus::Success
        }

        unsafe extern "C" fn compare_relation<Relation: PublishedRelation>(key: contracts::Address, row: contracts::Address) -> i32 {
            // The first field of the B ordered entry holds its graph address.
            let other = unsafe { *row.cast::<*const Relation>() };
            unsafe { (&*key.cast::<Relation>()).cmp(&*other) as i32 }
        }

        unsafe extern "C" fn release_relation<Relation: PublishedRelation>(graph: contracts::Address) {
            unsafe { drop(Arc::from_raw(graph.cast::<Relation>())) };
        }

        unsafe extern "C" fn build_task<Borrow: Native, Origin: Native + Clone, Relation: PublishedRelation, Guard: Native, Completion: Native>(context: Slot, destination: Slot) -> ReadStatus {
            let mut captures = <Box<Borrow> as Native>::empty();
            let mut outputs = <Vec<Borrow> as Native>::empty();
            let mut initialized = <Box<Borrow> as Native>::empty();
            let mut guards = <Vec<Guard> as Native>::empty();
            let mut completions = <Vec<Completion> as Native>::empty();
            #[repr(C)]
            struct Fields {
                captures: Slot,
                outputs: Slot,
                initialized: Slot,
                guards: Slot,
                completions: Slot,
            }
            #[repr(C)]
            struct Host {
                captures: ReadCallback,
                outputs: ReadCallback,
                initialized: ReadCallback,
                guards: ReadCallback,
                completions: ReadCallback,
            }
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_read_borrow_source_task"]
                fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
            }
            let status = unsafe {
                payload(
                    context,
                    Fields {
                        captures: contracts::slot(&mut captures),
                        outputs: contracts::slot(&mut outputs),
                        initialized: contracts::slot(&mut initialized),
                        guards: contracts::slot(&mut guards),
                        completions: contracts::slot(&mut completions),
                    },
                    Host {
                        captures: contracts::read_value::<Box<Borrow>>,
                        outputs: contracts::read_value::<Vec<Borrow>>,
                        initialized: contracts::read_value::<Box<Borrow>>,
                        guards: contracts::read_value::<Vec<Guard>>,
                        completions: contracts::read_value::<Vec<Completion>>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            unsafe {
                *destination.cast::<Source<Borrow, Origin, Relation, Guard, Completion>>() = Source::Task {
                    captures,
                    outputs,
                    initialized,
                    guards,
                    completions,
                };
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn build_task_output<Borrow: Native, Origin: Native + Clone, Relation: PublishedRelation, Guard: Native, Completion: Native>(context: Slot, destination: Slot) -> ReadStatus {
            let mut task = <Box<Borrow> as Native>::empty();
            let mut projection = <TaskProjection as Native>::empty();
            #[repr(C)]
            struct Fields {
                task: Slot,
                projection: Slot,
            }
            #[repr(C)]
            struct Host {
                task: ReadCallback,
                projection: ReadCallback,
            }
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_read_borrow_source_task_output"]
                fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
            }
            let status = unsafe {
                payload(
                    context,
                    Fields {
                        task: contracts::slot(&mut task),
                        projection: contracts::slot(&mut projection),
                    },
                    Host {
                        task: contracts::read_value::<Box<Borrow>>,
                        projection: contracts::read_value::<TaskProjection>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            unsafe {
                *destination.cast::<Source<Borrow, Origin, Relation, Guard, Completion>>() = Source::TaskOutput { task, projection };
            }
            ReadStatus::Success
        }
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_read_borrow_source"]
            fn read(
                input: contracts::Bytes,
                position: *mut usize,
                context: Slot,
                output: Slot,
                relations: Slot,
                host: Reader,
            ) -> ReadStatus;
        }
        impl<Borrow: Native, Origin: Native + Clone, Relation: PublishedRelation, Guard: Native, Completion: Native> Native for Source<Borrow, Origin, Relation, Guard, Completion> {
            fn empty() -> Self {
                Self::Unresolved
            }
            unsafe fn write(&self, destination: Slot) {
                match self {
                    Self::Data(id) => {
                        #[repr(C)]
                        struct Fields {
                            id: Slot,
                        }
                        #[repr(C)]
                        struct Host {
                            id: WriteCallback,
                        }
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_borrow_source_data"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Host,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                destination,
                                Fields {
                                    id: contracts::address(id).cast_mut(),
                                },
                                Host {
                                    id: contracts::write_value::<ValueIdentity>,
                                },
                                contracts::append,
                            )
                        }
                    }
                    Self::Parameter(id, indices) => {
                        #[repr(C)]
                        struct Fields {
                            id: Slot,
                            indices: Slot,
                        }
                        #[repr(C)]
                        struct Host {
                            id: WriteCallback,
                            indices: WriteCallback,
                        }
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_borrow_source_parameter"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Host,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                destination,
                                Fields {
                                    id: contracts::address(id).cast_mut(),
                                    indices: contracts::address(indices).cast_mut(),
                                },
                                Host {
                                    id: contracts::write_value::<ValueIdentity>,
                                    indices: contracts::write_value::<Vec<Option<Selector>>>,
                                },
                                contracts::append,
                            )
                        }
                    }
                    Self::Unresolved => {
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_borrow_source_unresolved"]
                            fn write(
                                output: Slot,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe { write(destination, contracts::append) }
                    }
                    Self::Inactive => {
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_borrow_source_inactive"]
                            fn write(
                                output: Slot,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe { write(destination, contracts::append) }
                    }
                    Self::External => {
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_borrow_source_external"]
                            fn write(
                                output: Slot,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe { write(destination, contracts::append) }
                    }
                    Self::Position(origin) => {
                        #[repr(C)]
                        struct Fields {
                            origin: Slot,
                        }
                        #[repr(C)]
                        struct Host {
                            origin: WriteCallback,
                        }
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_borrow_source_position"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Host,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                destination,
                                Fields {
                                    origin: contracts::address(origin).cast_mut(),
                                },
                                Host {
                                    origin: contracts::write_value::<Arc<Origin>>,
                                },
                                contracts::append,
                            )
                        }
                    }
                    Self::Element {
                        parent,
                        fields,
                        index,
                    } => {
                        #[repr(C)]
                        struct Fields {
                            parent: Slot,
                            fields: Slot,
                            index: Slot,
                        }
                        #[repr(C)]
                        struct Host {
                            parent: WriteCallback,
                            fields: WriteCallback,
                            index: WriteCallback,
                        }
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_borrow_source_element"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Host,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                destination,
                                Fields {
                                    parent: contracts::address(parent).cast_mut(),
                                    fields: contracts::address(fields).cast_mut(),
                                    index: contracts::address(index).cast_mut(),
                                },
                                Host {
                                    parent: contracts::write_value::<Box<Borrow>>,
                                    fields: contracts::write_value::<Vec<usize>>,
                                    index: contracts::write_value::<Option<Selector>>,
                                },
                                contracts::append,
                            )
                        }
                    }
                    Self::Projection { parent, fields } => {
                        #[repr(C)]
                        struct Fields {
                            parent: Slot,
                            fields: Slot,
                        }
                        #[repr(C)]
                        struct Host {
                            parent: WriteCallback,
                            fields: WriteCallback,
                        }
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_borrow_source_projection"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Host,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                destination,
                                Fields {
                                    parent: contracts::address(parent).cast_mut(),
                                    fields: contracts::address(fields).cast_mut(),
                                },
                                Host {
                                    parent: contracts::write_value::<Box<Borrow>>,
                                    fields: contracts::write_value::<Vec<usize>>,
                                },
                                contracts::append,
                            )
                        }
                    }
                    Self::Contents { origin, word } => {
                        #[repr(C)]
                        struct Fields {
                            origin: Slot,
                            word: Slot,
                        }
                        #[repr(C)]
                        struct Host {
                            origin: WriteCallback,
                            word: WriteCallback,
                        }
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_borrow_source_contents"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Host,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                destination,
                                Fields {
                                    origin: contracts::address(origin).cast_mut(),
                                    word: contracts::address(word).cast_mut(),
                                },
                                Host {
                                    origin: contracts::write_value::<Arc<Origin>>,
                                    word: contracts::write_value::<u32>,
                                },
                                contracts::append,
                            )
                        }
                    }
                    Self::Relation(graph, root) => {
                        let (selected, root) = Relation::publish_from(graph, *root);
                        let selected = Arc::into_raw(selected);
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_borrow_source_relation"]
                            fn write(
                                output: Slot,
                                relations: Slot,
                                graph: contracts::Address,
                                root: usize,
                                compare: unsafe extern "C" fn(contracts::Address, contracts::Address) -> i32,
                                write: WriteCallback,
                                release: contracts::ReleaseRelation,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                destination,
                                contracts::encoded_relations(destination, release_relation::<Relation>),
                                selected.cast(),
                                root,
                                compare_relation::<Relation>,
                                contracts::write_value::<Relation>,
                                release_relation::<Relation>,
                                contracts::append,
                            );
                        }
                    }
                    Self::Task {
                        captures,
                        outputs,
                        initialized,
                        guards,
                        completions,
                    } => {
                        #[repr(C)]
                        struct Fields {
                            captures: Slot,
                            outputs: Slot,
                            initialized: Slot,
                            guards: Slot,
                            completions: Slot,
                        }
                        #[repr(C)]
                        struct Host {
                            captures: WriteCallback,
                            outputs: WriteCallback,
                            initialized: WriteCallback,
                            guards: WriteCallback,
                            completions: WriteCallback,
                        }
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_borrow_source_task"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Host,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                destination,
                                Fields {
                                    captures: contracts::address(captures).cast_mut(),
                                    outputs: contracts::address(outputs).cast_mut(),
                                    initialized: contracts::address(initialized).cast_mut(),
                                    guards: contracts::address(guards).cast_mut(),
                                    completions: contracts::address(completions).cast_mut(),
                                },
                                Host {
                                    captures: contracts::write_value::<Box<Borrow>>,
                                    outputs: contracts::write_value::<Vec<Borrow>>,
                                    initialized: contracts::write_value::<Box<Borrow>>,
                                    guards: contracts::write_value::<Vec<Guard>>,
                                    completions: contracts::write_value::<Vec<Completion>>,
                                },
                                contracts::append,
                            )
                        }
                    }
                    Self::TaskOutput { task, projection } => {
                        #[repr(C)]
                        struct Fields {
                            task: Slot,
                            projection: Slot,
                        }
                        #[repr(C)]
                        struct Host {
                            task: WriteCallback,
                            projection: WriteCallback,
                        }
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_borrow_source_task_output"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Host,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                destination,
                                Fields {
                                    task: contracts::address(task).cast_mut(),
                                    projection: contracts::address(projection).cast_mut(),
                                },
                                Host {
                                    task: contracts::write_value::<Box<Borrow>>,
                                    projection: contracts::write_value::<TaskProjection>,
                                },
                                contracts::append,
                            )
                        }
                    }
                }
            }
            unsafe fn read(context: Slot, destination: &mut Self) -> ReadStatus {
                let (bytes, position) = unsafe { contracts::input(context) };
                unsafe {
                    read(
                        bytes,
                        position,
                        context,
                        contracts::slot(destination),
                        contracts::decoded_relations(context, release_relation::<Relation>),
                        Reader {
                            data: build_data::<Borrow, Origin, Relation, Guard, Completion>,
                            parameter: build_parameter::<Borrow, Origin, Relation, Guard, Completion>,
                            unresolved: build_unresolved::<Borrow, Origin, Relation, Guard, Completion>,
                            inactive: build_inactive::<Borrow, Origin, Relation, Guard, Completion>,
                            external: build_external::<Borrow, Origin, Relation, Guard, Completion>,
                            position: build_position::<Borrow, Origin, Relation, Guard, Completion>,
                            element: build_element::<Borrow, Origin, Relation, Guard, Completion>,
                            projection: build_projection::<Borrow, Origin, Relation, Guard, Completion>,
                            contents: build_contents::<Borrow, Origin, Relation, Guard, Completion>,
                            relation: build_relation::<Borrow, Origin, Relation, Guard, Completion>,
                            task: build_task::<Borrow, Origin, Relation, Guard, Completion>,
                            task_output: build_task_output::<Borrow, Origin, Relation, Guard, Completion>,
                            relation_reference: build_relation_reference::<Borrow, Origin, Relation, Guard, Completion>,
                        },
                    )
                }
            }
        }
    };


    #[repr(C)]
    struct Writer {
        source: unsafe extern "C" fn(Address, Slot) -> u32,
        condition: Write,
        append: unsafe extern "C" fn(Slot, *const u8, usize),
    }

    type PublishSource = unsafe extern "C" fn(Slot, Slot, Address);

    #[repr(C)]
    struct Reader {
        source: Read,
        condition: Read,
        publish: PublishSource,
    }

    #[repr(C)]
    struct Fields { source: Slot, condition: Slot, output: Slot }

    unsafe extern "C" {
        #[link_name = "bootstrap.condition_codec::encode_borrow_sources"]
        fn encode(tree: Address, stride: usize, path: usize, output: Slot, host: Writer);
        #[link_name = "bootstrap.condition_codec::decode_borrow_sources"]
        fn decode(input: Bytes, position: *mut usize, context: Slot, fields: Fields, host: Reader) -> ReadStatus;
    }

    impl<Borrow: Native, Origin: Native + Clone, Relation: PublishedRelation, Guard: Native, Completion: Native> Source<Borrow, Origin, Relation, Guard, Completion> {
        pub(crate) unsafe extern "C" fn write_borrow_source(source: Address, output: Slot) -> u32 {
            unsafe { write_value::<Self>(source, output) };
            u32::from(matches!(unsafe { &*source.cast::<Self>() }, Self::Inactive))
        }
    }

    unsafe fn write_sources(tree: Address, stride: usize, path: usize, output: Slot, source: unsafe extern "C" fn(Address, Slot) -> u32) {
        unsafe { encode(tree, stride, path, output, Writer { source, condition: write_value::<Condition>, append }) };
    }

    unsafe fn read_sources<S: Native>(context: Slot, output: Slot, publish: PublishSource) -> ReadStatus {
        let mut source = S::empty();
        let mut condition = Condition::empty();
        let fields = Fields { source: slot(&mut source), condition: slot(&mut condition), output };
        let host = Reader { source: read_value::<S>, condition: read_value::<Condition>, publish };
        let (input, position) = unsafe { input(context) };
        unsafe { decode(input, position, context, fields, host) }
    }

    impl<Borrow, Origin, Relation, Guard, Completion> Native
        for storage::EdgeTree<Source<Borrow, Origin, Relation, Guard, Completion>>
    where
        Borrow: Native,
        Origin: Native + Clone,
        Relation: PublishedRelation,
        Guard: Native,
        Completion: Native,
        Source<Borrow, Origin, Relation, Guard, Completion>: storage::BorrowEdgeKey,
    {
        fn empty() -> Self { Self::new() }

        unsafe fn write(&self, output: Slot) {
            let group = self.group();
            let (tree, stride) = group.traversal();
            unsafe { write_sources(tree, stride, group.condition_offset(), output, Source::<Borrow, Origin, Relation, Guard, Completion>::write_borrow_source) };
        }

        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            type Compiled<B, O, R, G, C> = Source<B, O, R, G, C>;
            let mut sources = Self::new();
            let status = unsafe { read_sources::<Compiled<Borrow, Origin, Relation, Guard, Completion>>(
                context, slot(&mut sources), publish_source::<Borrow, Origin, Relation, Guard, Completion>,
            ) };
            if status == ReadStatus::Success { *output = sources; }
            status
        }
    }

    unsafe extern "C" fn publish_source<Borrow, Origin, Relation, Guard, Completion>(
        output: Slot, source: Slot, path: Address,
    )
    where
        Source<Borrow, Origin, Relation, Guard, Completion>: storage::BorrowEdgeKey,
    {
        use crate::compiled_facts::conditions::Clause;
        type Compiled<B, O, R, G, C> = Source<B, O, R, G, C>;
        let output = unsafe { &mut *output.cast::<storage::EdgeTree<Compiled<Borrow, Origin, Relation, Guard, Completion>>>() };
        let source = std::mem::replace(
            unsafe { &mut *source.cast::<Compiled<Borrow, Origin, Relation, Guard, Completion>>() },
            Source::Unresolved,
        );
        let path = unsafe { &*path.cast::<Clause>() };
        output.insert_with(source, |_| path.clone());
    }

}

#[cfg(feature = "linker")]
pub(crate) mod addresses {
    use crate::{
        codec::{Decode, Encode, Reader, Result, Writer},
        compiled_facts::{Operand, origins::OriginList},
        ir::{Bits, layout::AddressLayout as Layout},
    };
    use std::sync::Arc;

    impl<Storage: super::NormalizeContract, Positions> super::NormalizeContract for Origin<Storage, Positions> {
        fn normalize_contract(&mut self, normal: &mut crate::compiled_facts::contract::Normalizer) {
            match &mut self.root {
                Root::Resource { borrow, .. } | Root::Dataset { borrow, .. } | Root::Derived(borrow)
                | Root::External(Identity::Storage(borrow)) => borrow.normalize_contract(normal),
                _ => {}
            }
        }
    }

    pub(crate) trait PublicAddressStorage: super::Native {
        fn public_address_storage(&self) -> Self;
    }

    #[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
    pub(crate) enum Root<Storage> {
        Local { base: usize, len: usize },
        Parameter(usize),
        Resource { borrow: Storage, index: Option<Operand> },
        Buffer(usize),
        Derived(Storage),
        External(Identity<Storage>),
        Dataset { borrow: Storage, index: Option<Operand> },
    }

    #[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
    pub(crate) enum Identity<Storage> {
        Constant(Bits),
        Value(OriginList),
        Storage(Storage),
    }

    #[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
    pub(crate) struct Origin<Storage, Positions> {
        pub(crate) root: Root<Storage>,
        pub(crate) layout: Layout,
        pub(crate) base: Layout,
        pub(crate) words: Arc<[u32]>,
        pub(crate) positions: Positions,
        pub(crate) writable: bool,
        pub(crate) initialized: Arc<[bool]>,
    }

    impl<Storage: PublicAddressStorage> Encode for Root<Storage> {
        fn encode(&self, writer: &mut Writer) { super::encode(self, writer); }
    }
    impl<Storage: PublicAddressStorage> Decode for Root<Storage> {
        fn decode(reader: &mut Reader<'_>) -> Result<Self> { super::decode(reader) }
    }

    impl<Storage: PublicAddressStorage> Encode for Identity<Storage> {
        fn encode(&self, writer: &mut Writer) { super::encode(self, writer); }
    }
    impl<Storage: PublicAddressStorage> Decode for Identity<Storage> {
        fn decode(reader: &mut Reader<'_>) -> Result<Self> { super::decode(reader) }
    }

    impl<Storage: PublicAddressStorage, Positions: Default> Encode for Origin<Storage, Positions> {
        fn encode(&self, writer: &mut Writer) { super::encode(self, writer); }
    }
    impl<Storage: PublicAddressStorage, Positions: Default> Decode for Origin<Storage, Positions> {
        fn decode(reader: &mut Reader<'_>) -> Result<Self> { super::decode(reader) }
    }

    const _: () = {
        use crate::codec::ReadStatus;
        use crate::codec::contracts::{
            self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
        };
        #[repr(C)]
        struct Reader {
            local: ReadCallback,
            parameter: ReadCallback,
            resource: ReadCallback,
            buffer: ReadCallback,
            derived: ReadCallback,
            external: ReadCallback,
            dataset: ReadCallback,
        }
        unsafe extern "C" fn build_local<Storage: PublicAddressStorage>(context: Slot, destination: Slot) -> ReadStatus {
            let mut base = <usize as Native>::empty();
            let mut len = <usize as Native>::empty();
            #[repr(C)]
            struct Fields {
                base: Slot,
                len: Slot,
            }
            #[repr(C)]
            struct Host {
                base: ReadCallback,
                len: ReadCallback,
            }
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_read_address_root_local"]
                fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
            }
            let status = unsafe {
                payload(
                    context,
                    Fields {
                        base: contracts::slot(&mut base),
                        len: contracts::slot(&mut len),
                    },
                    Host {
                        base: contracts::read_value::<usize>,
                        len: contracts::read_value::<usize>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            unsafe {
                *destination.cast::<Root<Storage>>() = Root::Local { base, len };
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn build_parameter<Storage: PublicAddressStorage>(context: Slot, destination: Slot) -> ReadStatus {
            let mut index = <usize as Native>::empty();
            #[repr(C)]
            struct Fields {
                index: Slot,
            }
            #[repr(C)]
            struct Host {
                index: ReadCallback,
            }
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_read_address_root_parameter"]
                fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
            }
            let status = unsafe {
                payload(
                    context,
                    Fields {
                        index: contracts::slot(&mut index),
                    },
                    Host {
                        index: contracts::read_value::<usize>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            unsafe {
                *destination.cast::<Root<Storage>>() = Root::Parameter(index);
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn build_resource<Storage: PublicAddressStorage>(context: Slot, destination: Slot) -> ReadStatus {
            let mut borrow = <Storage as Native>::empty();
            let mut index = <Option<Operand> as Native>::empty();
            #[repr(C)]
            struct Fields {
                borrow: Slot,
                index: Slot,
            }
            #[repr(C)]
            struct Host {
                borrow: ReadCallback,
                index: ReadCallback,
            }
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_read_address_root_resource"]
                fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
            }
            let status = unsafe {
                payload(
                    context,
                    Fields {
                        borrow: contracts::slot(&mut borrow),
                        index: contracts::slot(&mut index),
                    },
                    Host {
                        borrow: contracts::read_value::<Storage>,
                        index: contracts::read_value::<Option<Operand>>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            unsafe {
                *destination.cast::<Root<Storage>>() = Root::Resource { borrow, index };
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn build_buffer<Storage: PublicAddressStorage>(context: Slot, destination: Slot) -> ReadStatus {
            let mut binding = <usize as Native>::empty();
            #[repr(C)]
            struct Fields {
                binding: Slot,
            }
            #[repr(C)]
            struct Host {
                binding: ReadCallback,
            }
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_read_address_root_buffer"]
                fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
            }
            let status = unsafe {
                payload(
                    context,
                    Fields {
                        binding: contracts::slot(&mut binding),
                    },
                    Host {
                        binding: contracts::read_value::<usize>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            unsafe {
                *destination.cast::<Root<Storage>>() = Root::Buffer(binding);
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn build_derived<Storage: PublicAddressStorage>(context: Slot, destination: Slot) -> ReadStatus {
            let mut borrow = <Storage as Native>::empty();
            #[repr(C)]
            struct Fields {
                borrow: Slot,
            }
            #[repr(C)]
            struct Host {
                borrow: ReadCallback,
            }
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_read_address_root_derived"]
                fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
            }
            let status = unsafe {
                payload(
                    context,
                    Fields {
                        borrow: contracts::slot(&mut borrow),
                    },
                    Host {
                        borrow: contracts::read_value::<Storage>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            unsafe {
                *destination.cast::<Root<Storage>>() = Root::Derived(borrow);
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn build_external<Storage: PublicAddressStorage>(context: Slot, destination: Slot) -> ReadStatus {
            let mut identity = <Identity<Storage> as Native>::empty();
            #[repr(C)]
            struct Fields {
                identity: Slot,
            }
            #[repr(C)]
            struct Host {
                identity: ReadCallback,
            }
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_read_address_root_external"]
                fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
            }
            let status = unsafe {
                payload(
                    context,
                    Fields {
                        identity: contracts::slot(&mut identity),
                    },
                    Host {
                        identity: contracts::read_value::<Identity<Storage>>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            unsafe {
                *destination.cast::<Root<Storage>>() = Root::External(identity);
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn build_dataset<Storage: PublicAddressStorage>(context: Slot, destination: Slot) -> ReadStatus {
            let mut borrow = <Storage as Native>::empty();
            let mut index = <Option<Operand> as Native>::empty();
            #[repr(C)]
            struct Fields {
                borrow: Slot,
                index: Slot,
            }
            #[repr(C)]
            struct Host {
                borrow: ReadCallback,
                index: ReadCallback,
            }
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_read_address_root_dataset"]
                fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
            }
            let status = unsafe {
                payload(
                    context,
                    Fields {
                        borrow: contracts::slot(&mut borrow),
                        index: contracts::slot(&mut index),
                    },
                    Host {
                        borrow: contracts::read_value::<Storage>,
                        index: contracts::read_value::<Option<Operand>>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            unsafe {
                *destination.cast::<Root<Storage>>() = Root::Dataset { borrow, index };
            }
            ReadStatus::Success
        }
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_read_address_root"]
            fn read(
                input: contracts::Bytes,
                position: *mut usize,
                context: Slot,
                output: Slot,
                host: Reader,
            ) -> ReadStatus;
        }
        impl<Storage: PublicAddressStorage> Native for Root<Storage> {
            fn empty() -> Self {
                Self::Parameter(0)
            }
            unsafe fn write(&self, destination: Slot) {
                match self {
                    Self::Local { base, len } => {
                        #[repr(C)]
                        struct Fields {
                            base: Slot,
                            len: Slot,
                        }
                        #[repr(C)]
                        struct Host {
                            base: WriteCallback,
                            len: WriteCallback,
                        }
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_address_root_local"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Host,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                destination,
                                Fields {
                                    base: contracts::address(base).cast_mut(),
                                    len: contracts::address(len).cast_mut(),
                                },
                                Host {
                                    base: contracts::write_value::<usize>,
                                    len: contracts::write_value::<usize>,
                                },
                                contracts::append,
                            )
                        }
                    }
                    Self::Parameter(index) => {
                        #[repr(C)]
                        struct Fields {
                            index: Slot,
                        }
                        #[repr(C)]
                        struct Host {
                            index: WriteCallback,
                        }
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_address_root_parameter"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Host,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                destination,
                                Fields {
                                    index: contracts::address(index).cast_mut(),
                                },
                                Host {
                                    index: contracts::write_value::<usize>,
                                },
                                contracts::append,
                            )
                        }
                    }
                    Self::Resource { borrow, index } => {
                        #[repr(C)]
                        struct Fields {
                            borrow: Slot,
                            index: Slot,
                        }
                        #[repr(C)]
                        struct Host {
                            borrow: WriteCallback,
                            index: WriteCallback,
                        }
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_address_root_resource"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Host,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                destination,
                                Fields {
                                    borrow: contracts::address(borrow).cast_mut(),
                                    index: contracts::address(index).cast_mut(),
                                },
                                Host {
                                    borrow: contracts::write_value::<Storage>,
                                    index: contracts::write_value::<Option<Operand>>,
                                },
                                contracts::append,
                            )
                        }
                    }
                    Self::Buffer(binding) => {
                        #[repr(C)]
                        struct Fields {
                            binding: Slot,
                        }
                        #[repr(C)]
                        struct Host {
                            binding: WriteCallback,
                        }
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_address_root_buffer"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Host,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                destination,
                                Fields {
                                    binding: contracts::address(binding).cast_mut(),
                                },
                                Host {
                                    binding: contracts::write_value::<usize>,
                                },
                                contracts::append,
                            )
                        }
                    }
                    Self::Derived(borrow) => {
                        #[repr(C)]
                        struct Fields {
                            borrow: Slot,
                        }
                        #[repr(C)]
                        struct Host {
                            borrow: WriteCallback,
                        }
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_address_root_derived"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Host,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                destination,
                                Fields {
                                    borrow: contracts::address(borrow).cast_mut(),
                                },
                                Host {
                                    borrow: contracts::write_value::<Storage>,
                                },
                                contracts::append,
                            )
                        }
                    }
                    Self::External(identity) => {
                        #[repr(C)]
                        struct Fields {
                            identity: Slot,
                        }
                        #[repr(C)]
                        struct Host {
                            identity: WriteCallback,
                        }
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_address_root_external"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Host,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                destination,
                                Fields {
                                    identity: contracts::address(identity).cast_mut(),
                                },
                                Host {
                                    identity: contracts::write_value::<Identity<Storage>>,
                                },
                                contracts::append,
                            )
                        }
                    }
                    Self::Dataset { borrow, index } => {
                        #[repr(C)]
                        struct Fields {
                            borrow: Slot,
                            index: Slot,
                        }
                        #[repr(C)]
                        struct Host {
                            borrow: WriteCallback,
                            index: WriteCallback,
                        }
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_address_root_dataset"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Host,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                destination,
                                Fields {
                                    borrow: contracts::address(borrow).cast_mut(),
                                    index: contracts::address(index).cast_mut(),
                                },
                                Host {
                                    borrow: contracts::write_value::<Storage>,
                                    index: contracts::write_value::<Option<Operand>>,
                                },
                                contracts::append,
                            )
                        }
                    }
                }
            }
            unsafe fn read(context: Slot, destination: &mut Self) -> ReadStatus {
                let (bytes, position) = unsafe { contracts::input(context) };
                unsafe {
                    read(
                        bytes,
                        position,
                        context,
                        contracts::slot(destination),
                        Reader {
                            local: build_local::<Storage>,
                            parameter: build_parameter::<Storage>,
                            resource: build_resource::<Storage>,
                            buffer: build_buffer::<Storage>,
                            derived: build_derived::<Storage>,
                            external: build_external::<Storage>,
                            dataset: build_dataset::<Storage>,
                        },
                    )
                }
            }
        }
    };

    const _: () = {
        use crate::codec::ReadStatus;
        use crate::codec::contracts::{
            self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
        };
        #[repr(C)]
        struct Reader {
            constant: ReadCallback,
            value: ReadCallback,
            storage: ReadCallback,
        }
        unsafe extern "C" fn build_constant<Storage: PublicAddressStorage>(context: Slot, destination: Slot) -> ReadStatus {
            let mut bits = <Bits as Native>::empty();
            #[repr(C)]
            struct Fields {
                bits: Slot,
            }
            #[repr(C)]
            struct Host {
                bits: ReadCallback,
            }
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_read_address_identity_constant"]
                fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
            }
            let status = unsafe {
                payload(
                    context,
                    Fields {
                        bits: contracts::slot(&mut bits),
                    },
                    Host {
                        bits: contracts::read_value::<Bits>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            unsafe {
                *destination.cast::<Identity<Storage>>() = Identity::Constant(bits);
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn build_value<Storage: PublicAddressStorage>(context: Slot, destination: Slot) -> ReadStatus {
            let mut ids = OriginList::new();
            #[repr(C)]
            struct Fields {
                ids: Slot,
            }
            #[repr(C)]
            struct Host {
                ids: ReadCallback,
            }
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_read_address_identity_value"]
                fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
            }
            let status = unsafe {
                payload(
                    context,
                    Fields {
                        ids: contracts::slot(&mut ids),
                    },
                    Host {
                        ids: contracts::read_value::<OriginList>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            unsafe {
                *destination.cast::<Identity<Storage>>() = Identity::Value(ids);
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn build_storage<Storage: PublicAddressStorage>(context: Slot, destination: Slot) -> ReadStatus {
            let mut borrow = <Storage as Native>::empty();
            #[repr(C)]
            struct Fields {
                borrow: Slot,
            }
            #[repr(C)]
            struct Host {
                borrow: ReadCallback,
            }
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_read_address_identity_storage"]
                fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
            }
            let status = unsafe {
                payload(
                    context,
                    Fields {
                        borrow: contracts::slot(&mut borrow),
                    },
                    Host {
                        borrow: contracts::read_value::<Storage>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            unsafe {
                *destination.cast::<Identity<Storage>>() = Identity::Storage(borrow);
            }
            ReadStatus::Success
        }
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_read_address_identity"]
            fn read(
                input: contracts::Bytes,
                position: *mut usize,
                context: Slot,
                output: Slot,
                host: Reader,
            ) -> ReadStatus;
        }
        impl<Storage: PublicAddressStorage> Native for Identity<Storage> {
            fn empty() -> Self {
                Self::Constant(0)
            }
            unsafe fn write(&self, destination: Slot) {
                match self {
                    Self::Constant(bits) => {
                        #[repr(C)]
                        struct Fields {
                            bits: Slot,
                        }
                        #[repr(C)]
                        struct Host {
                            bits: WriteCallback,
                        }
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_address_identity_constant"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Host,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                destination,
                                Fields {
                                    bits: contracts::address(bits).cast_mut(),
                                },
                                Host {
                                    bits: contracts::write_value::<Bits>,
                                },
                                contracts::append,
                            )
                        }
                    }
                    Self::Value(ids) => {
                        #[repr(C)]
                        struct Fields {
                            ids: Slot,
                        }
                        #[repr(C)]
                        struct Host {
                            ids: WriteCallback,
                        }
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_address_identity_value"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Host,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                destination,
                                Fields {
                                    ids: contracts::address(ids).cast_mut(),
                                },
                                Host {
                                    ids: contracts::write_value::<OriginList>,
                                },
                                contracts::append,
                            )
                        }
                    }
                    Self::Storage(borrow) => {
                        let projected = borrow.public_address_storage();
                        let borrow = &projected;
                        #[repr(C)]
                        struct Fields {
                            borrow: Slot,
                        }
                        #[repr(C)]
                        struct Host {
                            borrow: WriteCallback,
                        }
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_address_identity_storage"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Host,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                destination,
                                Fields {
                                    borrow: contracts::address(borrow).cast_mut(),
                                },
                                Host {
                                    borrow: contracts::write_value::<Storage>,
                                },
                                contracts::append,
                            )
                        }
                    }
                }
            }
            unsafe fn read(context: Slot, destination: &mut Self) -> ReadStatus {
                let (bytes, position) = unsafe { contracts::input(context) };
                unsafe {
                    read(
                        bytes,
                        position,
                        context,
                        contracts::slot(destination),
                        Reader {
                            constant: build_constant::<Storage>,
                            value: build_value::<Storage>,
                            storage: build_storage::<Storage>,
                        },
                    )
                }
            }
        }
    };

    const _: () = {
        use crate::codec::ReadStatus;
        use crate::codec::contracts::{
            self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
        };
        #[repr(C)]
        struct Fields {
            root: Slot,
            layout: Slot,
            base: Slot,
            words: Slot,
            writable: Slot,
            initialized: Slot,
        }
        #[repr(C)]
        struct Writer {
            root: WriteCallback,
            layout: WriteCallback,
            base: WriteCallback,
            words: WriteCallback,
            writable: WriteCallback,
            initialized: WriteCallback,
        }
        #[repr(C)]
        struct Reader {
            root: ReadCallback,
            layout: ReadCallback,
            base: ReadCallback,
            words: ReadCallback,
            writable: ReadCallback,
            initialized: ReadCallback,
        }
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_write_address_origin"]
            fn write(output: Slot, fields: Fields, host: Writer);
            #[link_name = "bootstrap.contract_codec::contract_read_address_origin"]
            fn read(context: Slot, fields: Fields, host: Reader) -> ReadStatus;
        }
        unsafe extern "C" fn read_public_root<Storage: PublicAddressStorage>(context: Slot, output: Slot) -> ReadStatus {
            let root = unsafe { &mut *output.cast::<Root<Storage>>() };
            let status = unsafe { Root::read(context, root) };
            if status != ReadStatus::Success {
                return status;
            }
            if matches!(root, Root::Local { .. } | Root::Buffer(_)) {
                return unsafe {
                    contracts::fail(context, "模块公开地址合同不能包含被调函数的私有存储")
                };
            }
            ReadStatus::Success
        }
        impl<Storage: PublicAddressStorage, Positions: Default> Native for Origin<Storage, Positions> {
            fn empty() -> Self {
                Self {
                    root: <Root<Storage> as Native>::empty(),
                    layout: <Layout as Native>::empty(),
                    base: <Layout as Native>::empty(),
                    words: <Arc<[u32]> as Native>::empty(),
                    writable: <bool as Native>::empty(),
                    initialized: <Arc<[bool]> as Native>::empty(),
                    positions: Default::default(),
                }
            }
            unsafe fn write(&self, output: Slot) {
                unsafe {
                    write(
                        output,
                        Fields {
                            root: contracts::address(&self.root).cast_mut(),
                            layout: contracts::address(&self.layout).cast_mut(),
                            base: contracts::address(&self.base).cast_mut(),
                            words: contracts::address(&self.words).cast_mut(),
                            writable: contracts::address(&self.writable).cast_mut(),
                            initialized: contracts::address(&self.initialized).cast_mut(),
                        },
                        Writer {
                            root: contracts::write_value::<Root<Storage>>,
                            layout: contracts::write_value::<Layout>,
                            base: contracts::write_value::<Layout>,
                            words: contracts::write_value::<Arc<[u32]>>,
                            writable: contracts::write_value::<bool>,
                            initialized: contracts::write_value::<Arc<[bool]>>,
                        },
                    )
                }
            }
            unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                let status = unsafe {
                    read(
                        context,
                        Fields {
                            root: contracts::slot(&mut output.root),
                            layout: contracts::slot(&mut output.layout),
                            base: contracts::slot(&mut output.base),
                            words: contracts::slot(&mut output.words),
                            writable: contracts::slot(&mut output.writable),
                            initialized: contracts::slot(&mut output.initialized),
                        },
                        Reader {
                            root: read_public_root::<Storage>,
                            layout: contracts::read_value::<Layout>,
                            base: contracts::read_value::<Layout>,
                            words: contracts::read_value::<Arc<[u32]>>,
                            writable: contracts::read_value::<bool>,
                            initialized: contracts::read_value::<Arc<[bool]>>,
                        },
                    )
                };
                if status != ReadStatus::Success {
                    return status;
                }
                ReadStatus::Success
            }
        }
    };
}

#[cfg(feature = "linker")]
pub(crate) mod access {
    use crate::{
        ast::Access as AccessKind,
        codec::{Decode, Encode, Reader, Result, Writer},
        compiled_facts::{Operand, conditions::Condition},
        ir::layout::AddressLayout as Layout,
    };
    use super::Native;

    #[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
    pub(crate) enum Exclusion {
        Resource,
        Ownership,
        Position(AccessKind),
        View,
    }
    #[derive(Clone, PartialEq, Eq)]
    pub(crate) struct PositionAccess<Proof> {
        pub(crate) layout: Layout,
        pub(crate) written: Option<Proof>,
        pub(crate) writable: bool,
        pub(crate) initialized: bool,
        pub(crate) external_atomic: bool,
    }

    impl<Proof: Encode + Eq> Ord for PositionAccess<Proof> {
        fn cmp(&self, other: &Self) -> std::cmp::Ordering {
            (&self.layout, self.writable, self.initialized, self.external_atomic)
                .cmp(&(&other.layout, other.writable, other.initialized, other.external_atomic))
                .then_with(|| self.written.bytes().cmp(&other.written.bytes()))
        }
    }

    impl<Proof: Encode + Eq> PartialOrd for PositionAccess<Proof> {
        fn partial_cmp(&self, other: &Self) -> Option<std::cmp::Ordering> { Some(self.cmp(other)) }
    }

    #[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
    pub(crate) enum Access<Borrow, Position, Initialization, Path> {
        Resource { resources: Borrow, borrows: Borrow, kind: Exclusion, when: Path },
        Position { borrows: Borrow, when: Path, position: Position },
        Memory { borrows: Borrow, when: Path, access: AccessKind },
        Dataset { borrows: Borrow, when: Path, index: Option<Operand>, access: AccessKind, atomic: bool },
        Initialized { borrows: Borrow, initialized: Vec<Initialization>, when: Path },
        Stored { borrows: Borrow, word: u32, value: Borrow, when: Path },
    }

    impl<Borrow, Position, Initialization, Path> Access<Borrow, Position, Initialization, Path> {
    pub(crate) fn replace_when<T>(self, when: T) -> (Access<Borrow, Position, Initialization, T>, Path) {
        match self {
            Self::Resource { resources, borrows, kind, when: original } =>
                (Access::Resource { resources, borrows, kind, when }, original),
            Self::Position { borrows, position, when: original } =>
                (Access::Position { borrows, position, when }, original),
            Self::Memory { borrows, access, when: original } =>
                (Access::Memory { borrows, access, when }, original),
            Self::Dataset { borrows, index, access, atomic, when: original } =>
                (Access::Dataset { borrows, index, access, atomic, when }, original),
            Self::Initialized { borrows, initialized, when: original } =>
                (Access::Initialized { borrows, initialized, when }, original),
            Self::Stored { borrows, word, value, when: original } =>
                (Access::Stored { borrows, word, value, when }, original),
        }
    }
    }

    impl<Proof: Native> Decode for PositionAccess<Proof> {
        fn decode(reader: &mut Reader<'_>) -> Result<Self> { super::decode(reader) }
    }

    impl<Proof: Native> Encode for PositionAccess<Proof> {
        fn encode(&self, writer: &mut Writer) { super::encode(self, writer); }
    }

    impl<Borrow: Native, Proof: Native, Initialization: Native> Decode for Access<Borrow, PositionAccess<Proof>, Initialization, Condition> {
        fn decode(reader: &mut Reader<'_>) -> Result<Self> { super::decode(reader) }
    }

    impl<Borrow: Native, Proof: Native, Initialization: Native> Encode for Access<Borrow, PositionAccess<Proof>, Initialization, Condition> {
        fn encode(&self, writer: &mut Writer) { super::encode(self, writer); }
    }

    crate::codec::contracts::codec!(Exclusion);

    const _: () = {
        use crate::codec::ReadStatus;
        use crate::codec::contracts::{
            self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
        };
        #[repr(C)]
        struct Reader {
            resource: ReadCallback,
            ownership: ReadCallback,
            position: ReadCallback,
            view: ReadCallback,
        }
        unsafe extern "C" fn build_resource(_context: Slot, destination: Slot) -> ReadStatus {
            unsafe {
                *destination.cast::<Exclusion>() = Exclusion::Resource;
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn build_ownership(_context: Slot, destination: Slot) -> ReadStatus {
            unsafe {
                *destination.cast::<Exclusion>() = Exclusion::Ownership;
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn build_position(context: Slot, destination: Slot) -> ReadStatus {
            let mut access = <AccessKind as Native>::empty();
            #[repr(C)]
            struct Fields {
                access: Slot,
            }
            #[repr(C)]
            struct Host {
                access: ReadCallback,
            }
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_read_exclusion_position"]
                fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
            }
            let status = unsafe {
                payload(
                    context,
                    Fields {
                        access: contracts::slot(&mut access),
                    },
                    Host {
                        access: contracts::read_value::<AccessKind>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            unsafe {
                *destination.cast::<Exclusion>() = Exclusion::Position(access);
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn build_view(_context: Slot, destination: Slot) -> ReadStatus {
            unsafe {
                *destination.cast::<Exclusion>() = Exclusion::View;
            }
            ReadStatus::Success
        }
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_read_exclusion"]
            fn read(
                input: contracts::Bytes,
                position: *mut usize,
                context: Slot,
                output: Slot,
                host: Reader,
            ) -> ReadStatus;
        }
        impl Native for Exclusion {
            fn empty() -> Self {
                Self::Resource
            }
            unsafe fn write(&self, destination: Slot) {
                match self {
                    Self::Resource => {
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_exclusion_resource"]
                            fn write(
                                output: Slot,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe { write(destination, contracts::append) }
                    }
                    Self::Ownership => {
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_exclusion_ownership"]
                            fn write(
                                output: Slot,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe { write(destination, contracts::append) }
                    }
                    Self::Position(access) => {
                        #[repr(C)]
                        struct Fields {
                            access: Slot,
                        }
                        #[repr(C)]
                        struct Host {
                            access: WriteCallback,
                        }
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_exclusion_position"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Host,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                destination,
                                Fields {
                                    access: contracts::address(access).cast_mut(),
                                },
                                Host {
                                    access: contracts::write_value::<AccessKind>,
                                },
                                contracts::append,
                            )
                        }
                    }
                    Self::View => {
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_exclusion_view"]
                            fn write(
                                output: Slot,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe { write(destination, contracts::append) }
                    }
                }
            }
            unsafe fn read(context: Slot, destination: &mut Self) -> ReadStatus {
                let (bytes, position) = unsafe { contracts::input(context) };
                unsafe {
                    read(
                        bytes,
                        position,
                        context,
                        contracts::slot(destination),
                        Reader {
                            resource: build_resource,
                            ownership: build_ownership,
                            position: build_position,
                            view: build_view,
                        },
                    )
                }
            }
        }
    };

    const _: () = {
        use crate::codec::ReadStatus;
        use crate::codec::contracts::{
            self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
        };
        #[repr(C)]
        struct Fields {
            layout: Slot,
            written: Slot,
            writable: Slot,
            initialized: Slot,
        }
        #[repr(C)]
        struct Writer {
            layout: WriteCallback,
            written: WriteCallback,
            writable: WriteCallback,
            initialized: WriteCallback,
        }
        #[repr(C)]
        struct Reader {
            layout: ReadCallback,
            written: ReadCallback,
            writable: ReadCallback,
            initialized: ReadCallback,
        }
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_write_position_access"]
            fn write(output: Slot, fields: Fields, host: Writer);
            #[link_name = "bootstrap.contract_codec::contract_read_position_access"]
            fn read(context: Slot, fields: Fields, host: Reader) -> ReadStatus;
        }
        impl<Proof: Native> Native for PositionAccess<Proof> {
            fn empty() -> Self {
                Self {
                    layout: <Layout as Native>::empty(),
                    written: <Option<Proof> as Native>::empty(),
                    writable: <bool as Native>::empty(),
                    initialized: <bool as Native>::empty(),
                    external_atomic: false,
                }
            }
            unsafe fn write(&self, output: Slot) {
                unsafe {
                    write(
                        output,
                        Fields {
                            layout: contracts::address(&self.layout).cast_mut(),
                            written: contracts::address(&self.written).cast_mut(),
                            writable: contracts::address(&self.writable).cast_mut(),
                            initialized: contracts::address(&self.initialized).cast_mut(),
                        },
                        Writer {
                            layout: contracts::write_value::<Layout>,
                            written: contracts::write_value::<Option<Proof>>,
                            writable: contracts::write_value::<bool>,
                            initialized: contracts::write_value::<bool>,
                        },
                    )
                }
            }
            unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                let status = unsafe {
                    read(
                        context,
                        Fields {
                            layout: contracts::slot(&mut output.layout),
                            written: contracts::slot(&mut output.written),
                            writable: contracts::slot(&mut output.writable),
                            initialized: contracts::slot(&mut output.initialized),
                        },
                        Reader {
                            layout: contracts::read_value::<Layout>,
                            written: contracts::read_value::<Option<Proof>>,
                            writable: contracts::read_value::<bool>,
                            initialized: contracts::read_value::<bool>,
                        },
                    )
                };
                if status != ReadStatus::Success {
                    return status;
                }
                ReadStatus::Success
            }
        }
    };

    const _: () = {
        use crate::codec::ReadStatus;
        use crate::codec::contracts::{
            self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
        };
        #[repr(C)]
        struct Reader {
            resource: ReadCallback,
            position: ReadCallback,
            memory: ReadCallback,
            dataset: ReadCallback,
            initialized: ReadCallback,
            stored: ReadCallback,
            external_atomic: ReadCallback,
        }
        unsafe extern "C" fn build_resource<Borrow: Native, Proof: Native, Initialization: Native>(context: Slot, destination: Slot) -> ReadStatus {
            let mut resources = <Borrow as Native>::empty();
            let mut borrows = <Borrow as Native>::empty();
            let mut kind = <Exclusion as Native>::empty();
            let mut when = <Condition as Native>::empty();
            #[repr(C)]
            struct Fields {
                resources: Slot,
                borrows: Slot,
                kind: Slot,
                when: Slot,
            }
            #[repr(C)]
            struct Host {
                resources: ReadCallback,
                borrows: ReadCallback,
                kind: ReadCallback,
                when: ReadCallback,
            }
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_read_view_access_resource"]
                fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
            }
            let status = unsafe {
                payload(
                    context,
                    Fields {
                        resources: contracts::slot(&mut resources),
                        borrows: contracts::slot(&mut borrows),
                        kind: contracts::slot(&mut kind),
                        when: contracts::slot(&mut when),
                    },
                    Host {
                        resources: contracts::read_value::<Borrow>,
                        borrows: contracts::read_value::<Borrow>,
                        kind: contracts::read_value::<Exclusion>,
                        when: contracts::read_value::<Condition>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            unsafe {
                *destination.cast::<Access<Borrow, PositionAccess<Proof>, Initialization, Condition>>() = Access::Resource {
                    resources,
                    borrows,
                    kind,
                    when,
                };
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn build_position<Borrow: Native, Proof: Native, Initialization: Native>(context: Slot, destination: Slot) -> ReadStatus {
            unsafe { position_payload::<Borrow, Proof, Initialization>(context, destination, false) }
        }
        unsafe extern "C" fn build_external_atomic<Borrow: Native, Proof: Native, Initialization: Native>(context: Slot, destination: Slot) -> ReadStatus {
            unsafe { position_payload::<Borrow, Proof, Initialization>(context, destination, true) }
        }
        unsafe fn position_payload<Borrow: Native, Proof: Native, Initialization: Native>(context: Slot, destination: Slot, external_atomic: bool) -> ReadStatus {
            let mut borrows = <Borrow as Native>::empty();
            let mut when = <Condition as Native>::empty();
            let mut position = <PositionAccess<Proof> as Native>::empty();
            position.external_atomic = external_atomic;
            #[repr(C)]
            struct Fields {
                borrows: Slot,
                when: Slot,
                position: Slot,
            }
            #[repr(C)]
            struct Host {
                borrows: ReadCallback,
                when: ReadCallback,
                position: ReadCallback,
            }
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_read_view_access_position"]
                fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
            }
            let status = unsafe {
                payload(
                    context,
                    Fields {
                        borrows: contracts::slot(&mut borrows),
                        when: contracts::slot(&mut when),
                        position: contracts::slot(&mut position),
                    },
                    Host {
                        borrows: contracts::read_value::<Borrow>,
                        when: contracts::read_value::<Condition>,
                        position: contracts::read_value::<PositionAccess<Proof>>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            unsafe {
                *destination.cast::<Access<Borrow, PositionAccess<Proof>, Initialization, Condition>>() = Access::Position {
                    borrows,
                    when,
                    position,
                };
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn build_memory<Borrow: Native, Proof: Native, Initialization: Native>(context: Slot, destination: Slot) -> ReadStatus {
            let mut borrows = <Borrow as Native>::empty();
            let mut when = <Condition as Native>::empty();
            let mut access = <AccessKind as Native>::empty();
            #[repr(C)]
            struct Fields {
                borrows: Slot,
                when: Slot,
                access: Slot,
            }
            #[repr(C)]
            struct Host {
                borrows: ReadCallback,
                when: ReadCallback,
                access: ReadCallback,
            }
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_read_view_access_memory"]
                fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
            }
            let status = unsafe {
                payload(
                    context,
                    Fields {
                        borrows: contracts::slot(&mut borrows),
                        when: contracts::slot(&mut when),
                        access: contracts::slot(&mut access),
                    },
                    Host {
                        borrows: contracts::read_value::<Borrow>,
                        when: contracts::read_value::<Condition>,
                        access: contracts::read_value::<AccessKind>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            unsafe {
                *destination.cast::<Access<Borrow, PositionAccess<Proof>, Initialization, Condition>>() = Access::Memory {
                    borrows,
                    when,
                    access,
                };
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn build_dataset<Borrow: Native, Proof: Native, Initialization: Native>(context: Slot, destination: Slot) -> ReadStatus {
            let mut borrows = <Borrow as Native>::empty();
            let mut when = <Condition as Native>::empty();
            let mut index = <Option<Operand> as Native>::empty();
            let mut access = <AccessKind as Native>::empty();
            let mut atomic = <bool as Native>::empty();
            #[repr(C)]
            struct Fields {
                borrows: Slot,
                when: Slot,
                index: Slot,
                access: Slot,
                atomic: Slot,
            }
            #[repr(C)]
            struct Host {
                borrows: ReadCallback,
                when: ReadCallback,
                index: ReadCallback,
                access: ReadCallback,
                atomic: ReadCallback,
            }
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_read_view_access_dataset"]
                fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
            }
            let status = unsafe {
                payload(
                    context,
                    Fields {
                        borrows: contracts::slot(&mut borrows),
                        when: contracts::slot(&mut when),
                        index: contracts::slot(&mut index),
                        access: contracts::slot(&mut access),
                        atomic: contracts::slot(&mut atomic),
                    },
                    Host {
                        borrows: contracts::read_value::<Borrow>,
                        when: contracts::read_value::<Condition>,
                        index: contracts::read_value::<Option<Operand>>,
                        access: contracts::read_value::<AccessKind>,
                        atomic: contracts::read_value::<bool>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            unsafe {
                *destination.cast::<Access<Borrow, PositionAccess<Proof>, Initialization, Condition>>() = Access::Dataset {
                    borrows,
                    when,
                    index,
                    access,
                    atomic,
                };
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn build_initialized<Borrow: Native, Proof: Native, Initialization: Native>(context: Slot, destination: Slot) -> ReadStatus {
            let mut borrows = <Borrow as Native>::empty();
            let mut initialized = <Vec<Initialization> as Native>::empty();
            let mut when = <Condition as Native>::empty();
            #[repr(C)]
            struct Fields {
                borrows: Slot,
                initialized: Slot,
                when: Slot,
            }
            #[repr(C)]
            struct Host {
                borrows: ReadCallback,
                initialized: ReadCallback,
                when: ReadCallback,
            }
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_read_view_access_initialized"]
                fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
            }
            let status = unsafe {
                payload(
                    context,
                    Fields {
                        borrows: contracts::slot(&mut borrows),
                        initialized: contracts::slot(&mut initialized),
                        when: contracts::slot(&mut when),
                    },
                    Host {
                        borrows: contracts::read_value::<Borrow>,
                        initialized: contracts::read_value::<Vec<Initialization>>,
                        when: contracts::read_value::<Condition>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            unsafe {
                *destination.cast::<Access<Borrow, PositionAccess<Proof>, Initialization, Condition>>() = Access::Initialized {
                    borrows,
                    initialized,
                    when,
                };
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn build_stored<Borrow: Native, Proof: Native, Initialization: Native>(context: Slot, destination: Slot) -> ReadStatus {
            let mut borrows = <Borrow as Native>::empty();
            let mut word = <u32 as Native>::empty();
            let mut value = <Borrow as Native>::empty();
            let mut when = <Condition as Native>::empty();
            #[repr(C)]
            struct Fields {
                borrows: Slot,
                word: Slot,
                value: Slot,
                when: Slot,
            }
            #[repr(C)]
            struct Host {
                borrows: ReadCallback,
                word: ReadCallback,
                value: ReadCallback,
                when: ReadCallback,
            }
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_read_view_access_stored"]
                fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
            }
            let status = unsafe {
                payload(
                    context,
                    Fields {
                        borrows: contracts::slot(&mut borrows),
                        word: contracts::slot(&mut word),
                        value: contracts::slot(&mut value),
                        when: contracts::slot(&mut when),
                    },
                    Host {
                        borrows: contracts::read_value::<Borrow>,
                        word: contracts::read_value::<u32>,
                        value: contracts::read_value::<Borrow>,
                        when: contracts::read_value::<Condition>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            unsafe {
                *destination.cast::<Access<Borrow, PositionAccess<Proof>, Initialization, Condition>>() = Access::Stored {
                    borrows,
                    word,
                    value,
                    when,
                };
            }
            ReadStatus::Success
        }
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_read_view_access"]
            fn read(
                input: contracts::Bytes,
                position: *mut usize,
                context: Slot,
                output: Slot,
                host: Reader,
            ) -> ReadStatus;
        }
        impl<Borrow: Native, Proof: Native, Initialization: Native> Native for Access<Borrow, PositionAccess<Proof>, Initialization, Condition> {
            fn empty() -> Self {
                Self::Memory {
                    borrows: Borrow::empty(),
                    when: Condition::constant(false),
                    access: AccessKind::Read,
                }
            }
            unsafe fn write(&self, destination: Slot) {
                match self {
                    Self::Resource {
                        resources,
                        borrows,
                        kind,
                        when,
                    } => {
                        #[repr(C)]
                        struct Fields {
                            resources: Slot,
                            borrows: Slot,
                            kind: Slot,
                            when: Slot,
                        }
                        #[repr(C)]
                        struct Host {
                            resources: WriteCallback,
                            borrows: WriteCallback,
                            kind: WriteCallback,
                            when: WriteCallback,
                        }
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_view_access_resource"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Host,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                destination,
                                Fields {
                                    resources: contracts::address(resources).cast_mut(),
                                    borrows: contracts::address(borrows).cast_mut(),
                                    kind: contracts::address(kind).cast_mut(),
                                    when: contracts::address(when).cast_mut(),
                                },
                                Host {
                                    resources: contracts::write_value::<Borrow>,
                                    borrows: contracts::write_value::<Borrow>,
                                    kind: contracts::write_value::<Exclusion>,
                                    when: contracts::write_value::<Condition>,
                                },
                                contracts::append,
                            )
                        }
                    }
                    Self::Position {
                        borrows,
                        when,
                        position,
                    } => {
                        #[repr(C)]
                        struct Fields {
                            borrows: Slot,
                            when: Slot,
                            position: Slot,
                        }
                        #[repr(C)]
                        struct Host {
                            borrows: WriteCallback,
                            when: WriteCallback,
                            position: WriteCallback,
                        }
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_view_access_position"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Host,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                                external_atomic: u32,
                            );
                        }
                        unsafe {
                            write(
                                destination,
                                Fields {
                                    borrows: contracts::address(borrows).cast_mut(),
                                    when: contracts::address(when).cast_mut(),
                                    position: contracts::address(position).cast_mut(),
                                },
                                Host {
                                    borrows: contracts::write_value::<Borrow>,
                                    when: contracts::write_value::<Condition>,
                                    position: contracts::write_value::<PositionAccess<Proof>>,
                                },
                                contracts::append,
                                u32::from(position.external_atomic),
                            )
                        }
                    }
                    Self::Memory {
                        borrows,
                        when,
                        access,
                    } => {
                        #[repr(C)]
                        struct Fields {
                            borrows: Slot,
                            when: Slot,
                            access: Slot,
                        }
                        #[repr(C)]
                        struct Host {
                            borrows: WriteCallback,
                            when: WriteCallback,
                            access: WriteCallback,
                        }
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_view_access_memory"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Host,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                destination,
                                Fields {
                                    borrows: contracts::address(borrows).cast_mut(),
                                    when: contracts::address(when).cast_mut(),
                                    access: contracts::address(access).cast_mut(),
                                },
                                Host {
                                    borrows: contracts::write_value::<Borrow>,
                                    when: contracts::write_value::<Condition>,
                                    access: contracts::write_value::<AccessKind>,
                                },
                                contracts::append,
                            )
                        }
                    }
                    Self::Dataset {
                        borrows,
                        when,
                        index,
                        access,
                        atomic,
                    } => {
                        #[repr(C)]
                        struct Fields {
                            borrows: Slot,
                            when: Slot,
                            index: Slot,
                            access: Slot,
                            atomic: Slot,
                        }
                        #[repr(C)]
                        struct Host {
                            borrows: WriteCallback,
                            when: WriteCallback,
                            index: WriteCallback,
                            access: WriteCallback,
                            atomic: WriteCallback,
                        }
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_view_access_dataset"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Host,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                destination,
                                Fields {
                                    borrows: contracts::address(borrows).cast_mut(),
                                    when: contracts::address(when).cast_mut(),
                                    index: contracts::address(index).cast_mut(),
                                    access: contracts::address(access).cast_mut(),
                                    atomic: contracts::address(atomic).cast_mut(),
                                },
                                Host {
                                    borrows: contracts::write_value::<Borrow>,
                                    when: contracts::write_value::<Condition>,
                                    index: contracts::write_value::<Option<Operand>>,
                                    access: contracts::write_value::<AccessKind>,
                                    atomic: contracts::write_value::<bool>,
                                },
                                contracts::append,
                            )
                        }
                    }
                    Self::Initialized {
                        borrows,
                        initialized,
                        when,
                    } => {
                        #[repr(C)]
                        struct Fields {
                            borrows: Slot,
                            initialized: Slot,
                            when: Slot,
                        }
                        #[repr(C)]
                        struct Host {
                            borrows: WriteCallback,
                            initialized: WriteCallback,
                            when: WriteCallback,
                        }
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_view_access_initialized"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Host,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                destination,
                                Fields {
                                    borrows: contracts::address(borrows).cast_mut(),
                                    initialized: contracts::address(initialized).cast_mut(),
                                    when: contracts::address(when).cast_mut(),
                                },
                                Host {
                                    borrows: contracts::write_value::<Borrow>,
                                    initialized: contracts::write_value::<Vec<Initialization>>,
                                    when: contracts::write_value::<Condition>,
                                },
                                contracts::append,
                            )
                        }
                    }
                    Self::Stored {
                        borrows,
                        word,
                        value,
                        when,
                    } => {
                        #[repr(C)]
                        struct Fields {
                            borrows: Slot,
                            word: Slot,
                            value: Slot,
                            when: Slot,
                        }
                        #[repr(C)]
                        struct Host {
                            borrows: WriteCallback,
                            word: WriteCallback,
                            value: WriteCallback,
                            when: WriteCallback,
                        }
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_view_access_stored"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Host,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                destination,
                                Fields {
                                    borrows: contracts::address(borrows).cast_mut(),
                                    word: contracts::address(word).cast_mut(),
                                    value: contracts::address(value).cast_mut(),
                                    when: contracts::address(when).cast_mut(),
                                },
                                Host {
                                    borrows: contracts::write_value::<Borrow>,
                                    word: contracts::write_value::<u32>,
                                    value: contracts::write_value::<Borrow>,
                                    when: contracts::write_value::<Condition>,
                                },
                                contracts::append,
                            )
                        }
                    }
                }
            }
            unsafe fn read(context: Slot, destination: &mut Self) -> ReadStatus {
                let (bytes, position) = unsafe { contracts::input(context) };
                unsafe {
                    read(
                        bytes,
                        position,
                        context,
                        contracts::slot(destination),
                        Reader {
                            resource: build_resource::<Borrow, Proof, Initialization>,
                            position: build_position::<Borrow, Proof, Initialization>,
                            memory: build_memory::<Borrow, Proof, Initialization>,
                            dataset: build_dataset::<Borrow, Proof, Initialization>,
                            initialized: build_initialized::<Borrow, Proof, Initialization>,
                            stored: build_stored::<Borrow, Proof, Initialization>,
                                external_atomic: build_external_atomic::<Borrow, Proof, Initialization>,
                        },
                    )
                }
            }
        }
    };
}

#[cfg(feature = "linker")]
pub(crate) mod task_guard {
    use crate::{ast::OutputCondition, codec::{ReadStatus, types::Bytes},
        compiled_facts::{Operand, ValueIdentity}, ir::{Reg, Scalar, Ty}};
    use std::{collections::BTreeMap, ffi::c_void, sync::Arc};
    use super::{self as contracts, Native, Slot};

    type Address = *mut c_void;

    #[repr(C)]
    #[derive(Clone, Copy)]
    pub(crate) struct SnapshotOperand {
        value: Operand,
        present: u32,
    }

    impl From<Option<Operand>> for SnapshotOperand {
        fn from(value: Option<Operand>) -> Self {
            Self {
                value: value.unwrap_or(Operand::Constant(Scalar::U32, 0)),
                present: u32::from(value.is_some()),
            }
        }
    }

    impl SnapshotOperand {
        pub(crate) fn operand(self) -> Option<Operand> { (self.present != 0).then_some(self.value) }
    }

    impl Native for SnapshotOperand {
        fn empty() -> Self { None.into() }

        unsafe fn write(&self, output: Slot) {
            unsafe { self.operand().write(output) };
        }

        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            let mut value = None::<Operand>;
            let status = unsafe { Native::read(context, &mut value) };
            if status == ReadStatus::Success { *output = value.into(); }
            status
        }
    }

    #[repr(C)]
    struct SnapshotRow {
        name: Bytes,
        ty: *const Ty,
        words: *const SnapshotOperand,
        count: usize,
    }

    #[repr(C)]
    struct Cursor { front: usize, back: usize }

    #[derive(Default)]
    #[repr(C)]
    pub(crate) struct TaskSnapshots {
        records: Address,
        root: usize,
        pub(crate) count: usize,
        capacity: usize,
    }

    // The native store mutates only through an exclusive borrow. Each retained Ty
    // has its own shared lifetime. Read cursors borrow storage without retaining it.
    unsafe impl Send for TaskSnapshots where Ty: Send + Sync {}
    unsafe impl Sync for TaskSnapshots where Ty: Send + Sync {}

    unsafe extern "C" {
        #[link_name = "bootstrap.compiled_task_inputs::insert_task_snapshot"]
        fn insert_snapshot(output: &mut TaskSnapshots, row: SnapshotRow, drop_type: unsafe extern "C" fn(*const Ty));
        #[link_name = "bootstrap.compiled_task_inputs::clone_task_snapshots"]
        fn clone_snapshots(source: &TaskSnapshots, output: &mut TaskSnapshots,
            retain_type: unsafe extern "C" fn(*const Ty) -> *const Ty);
        #[link_name = "bootstrap.compiled_task_inputs::clear_task_snapshots"]
        fn clear_snapshots(output: &mut TaskSnapshots, drop_type: unsafe extern "C" fn(*const Ty));
        #[link_name = "bootstrap.compiled_task_inputs::task_snapshot_cursor"]
        fn snapshot_cursor(source: &TaskSnapshots) -> Cursor;
        #[link_name = "bootstrap.compiled_task_inputs::next_task_snapshot"]
        fn next_snapshot(source: &TaskSnapshots, cursor: &mut Cursor) -> *const SnapshotRow;
        #[link_name = "codec.value_format::contract_write_text"]
        fn write_text(value: Bytes, output: Slot, append: unsafe extern "C" fn(Slot, *const u8, usize));
    }

    pub(crate) unsafe extern "C" fn keep_type(ty: *const Ty) -> *const Ty {
        Arc::into_raw(Arc::new(unsafe { &*ty }.clone()))
    }

    unsafe extern "C" fn retain_type(ty: *const Ty) -> *const Ty {
        unsafe { Arc::increment_strong_count(ty) };
        ty
    }

    pub(crate) unsafe extern "C" fn drop_type(ty: *const Ty) {
        drop(unsafe { Arc::from_raw(ty) });
    }

    impl Clone for TaskSnapshots {
        fn clone(&self) -> Self {
            let mut output = Self::default();
            unsafe { clone_snapshots(self, &mut output, retain_type) };
            output
        }
    }

    impl Drop for TaskSnapshots {
        fn drop(&mut self) {
            unsafe { clear_snapshots(self, drop_type) };
        }
    }

    impl Native for TaskSnapshots {
        fn empty() -> Self { Self::default() }

        unsafe fn write(&self, output: Slot) {
            unsafe extern "C" fn name(name: contracts::Address, output: Slot) {
                unsafe { write_text(*name.cast::<Bytes>(), output, contracts::append) };
            }

            unsafe extern "C" fn fields(source: contracts::Address, output: Slot) {
                let row = unsafe { &*source.cast::<SnapshotRow>() };
                let words = unsafe { std::slice::from_raw_parts(row.words, row.count) };
                unsafe {
                    contracts::write_pair_with(row.ty.cast(), contracts::address(&words), output,
                        contracts::write_value::<Ty>, contracts::write_slice_value::<SnapshotOperand>);
                }
            }

            unsafe extern "C" fn row(source: contracts::Address, output: Slot) {
                let row = unsafe { *source.cast::<&SnapshotRow>() };
                unsafe { contracts::write_pair_with(contracts::address(&row.name), contracts::address(row), output, name, fields) };
            }

            let mut cursor = unsafe { snapshot_cursor(self) };
            let rows = std::iter::from_fn(|| unsafe { next_snapshot(self, &mut cursor).as_ref() });
            unsafe { contracts::write_entries(self.count, rows, output, row) };
        }

        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            unsafe extern "C" fn row(context: Slot, destination: Slot) -> ReadStatus {
                let mut row = <(String, (Ty, Vec<SnapshotOperand>))>::empty();
                let status = unsafe { Native::read(context, &mut row) };
                if status == ReadStatus::Success {
                    let (name, (ty, words)) = row;
                    let row = SnapshotRow { name: Bytes::of(&name), ty: Arc::into_raw(Arc::new(ty)),
                        words: words.as_ptr(), count: words.len() };
                    let destination = unsafe { &mut *destination.cast::<TaskSnapshots>() };
                    unsafe { insert_snapshot(destination, row, drop_type) };
                }
                status
            }

            unsafe { contracts::read_entries(context, contracts::slot(output), row) }
        }
    }

    // The task keeps the original output predicate and the actual input words it names.
    #[derive(Clone)]
    pub(crate) struct Guard<Borrow, Model, Proof> {
        pub(crate) target:Borrow,
        pub(crate) ty:Ty,
        pub(crate) clauses:Vec<(Vec<usize>,OutputCondition)>,
        pub(crate) result:Ty,
        pub(crate) model:Option<Model>,
        pub(crate) arguments:BTreeMap<ValueIdentity,Proof>,
        pub(crate) returned:Vec<Reg>,
        pub(crate) inputs:TaskSnapshots,
    }

    impl<Borrow: Native, Model: Native, Proof: Native> Ord for Guard<Borrow, Model, Proof> {
        fn cmp(&self,other:&Self)->std::cmp::Ordering {
            use crate::codec::Encode;
            self.bytes().cmp(&other.bytes())
        }
    }
    impl<Borrow: Native, Model: Native, Proof: Native> PartialOrd for Guard<Borrow, Model, Proof> {
        fn partial_cmp(&self,other:&Self)->Option<std::cmp::Ordering> {Some(self.cmp(other))}
    }
    impl<Borrow: Native, Model: Native, Proof: Native> PartialEq for Guard<Borrow, Model, Proof> {
        fn eq(&self,other:&Self)->bool {self.cmp(other).is_eq()}
    }
    impl<Borrow: Native, Model: Native, Proof: Native> Eq for Guard<Borrow, Model, Proof> {}

    // Physical construction for the original public contract wire.
    impl<Borrow: Native, Model: Native, Proof: Native> crate::codec::Encode for Guard<Borrow, Model, Proof> {
        fn encode(&self, writer: &mut crate::codec::Writer) { contracts::encode(self, writer); }
    }

    impl<Borrow: Native, Model: Native, Proof: Native> crate::codec::Decode for Guard<Borrow, Model, Proof> {
        fn decode(reader: &mut crate::codec::Reader<'_>) -> crate::codec::Result<Self> { contracts::decode(reader) }
    }


    const _: () = {
        use crate::codec::ReadStatus;
        use crate::codec::contracts::{
            self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
        };
        #[repr(C)]
        struct Fields {
            target: Slot,
            ty: Slot,
            clauses: Slot,
            result: Slot,
            model: Slot,
            arguments: Slot,
            returned: Slot,
            inputs: Slot,
        }
        #[repr(C)]
        struct Writer {
            target: WriteCallback,
            ty: WriteCallback,
            clauses: WriteCallback,
            result: WriteCallback,
            model: WriteCallback,
            arguments: WriteCallback,
            returned: WriteCallback,
            inputs: WriteCallback,
        }
        #[repr(C)]
        struct Reader {
            target: ReadCallback,
            ty: ReadCallback,
            clauses: ReadCallback,
            result: ReadCallback,
            model: ReadCallback,
            arguments: ReadCallback,
            returned: ReadCallback,
            inputs: ReadCallback,
        }
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_write_task_guard"]
            fn write(output: Slot, fields: Fields, host: Writer);
            #[link_name = "bootstrap.contract_codec::contract_read_task_guard"]
            fn read(context: Slot, fields: Fields, host: Reader) -> ReadStatus;
        }
        impl<Borrow: Native, Model: Native, Proof: Native> Native for Guard<Borrow, Model, Proof> {
            fn empty() -> Self {
                Self {
                    target: <Borrow as Native>::empty(),
                    ty: <Ty as Native>::empty(),
                    clauses: <Vec<(Vec<usize>, crate::ast::OutputCondition)> as Native>::empty(),
                    result: <Ty as Native>::empty(),
                    model: <Option<Model> as Native>::empty(),
                    arguments: <BTreeMap<ValueIdentity, Proof> as Native>::empty(),
                    returned: <Vec<Reg> as Native>::empty(),
                    inputs: <TaskSnapshots as Native>::empty(),
                }
            }
            unsafe fn write(&self, output: Slot) {
                unsafe {
                    write(
                        output,
                        Fields {
                            target: contracts::address(&self.target).cast_mut(),
                            ty: contracts::address(&self.ty).cast_mut(),
                            clauses: contracts::address(&self.clauses).cast_mut(),
                            result: contracts::address(&self.result).cast_mut(),
                            model: contracts::address(&self.model).cast_mut(),
                            arguments: contracts::address(&self.arguments).cast_mut(),
                            returned: contracts::address(&self.returned).cast_mut(),
                            inputs: contracts::address(&self.inputs).cast_mut(),
                        },
                        Writer {
                            target: contracts::write_value::<Borrow>,
                            ty: contracts::write_value::<Ty>,
                            clauses: contracts::write_value::<
                                Vec<(Vec<usize>, crate::ast::OutputCondition)>,
                            >,
                            result: contracts::write_value::<Ty>,
                            model: contracts::write_value::<Option<Model>>,
                            arguments: contracts::write_value::<BTreeMap<ValueIdentity, Proof>>,
                            returned: contracts::write_value::<Vec<Reg>>,
                            inputs: contracts::write_value::<
                                TaskSnapshots,
                            >,
                        },
                    )
                }
            }
            unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                let status = unsafe {
                    read(
                        context,
                        Fields {
                            target: contracts::slot(&mut output.target),
                            ty: contracts::slot(&mut output.ty),
                            clauses: contracts::slot(&mut output.clauses),
                            result: contracts::slot(&mut output.result),
                            model: contracts::slot(&mut output.model),
                            arguments: contracts::slot(&mut output.arguments),
                            returned: contracts::slot(&mut output.returned),
                            inputs: contracts::slot(&mut output.inputs),
                        },
                        Reader {
                            target: contracts::read_value::<Borrow>,
                            ty: contracts::read_value::<Ty>,
                            clauses: contracts::read_value::<
                                Vec<(Vec<usize>, crate::ast::OutputCondition)>,
                            >,
                            result: contracts::read_value::<Ty>,
                            model: contracts::read_value::<Option<Model>>,
                            arguments: contracts::read_value::<BTreeMap<ValueIdentity, Proof>>,
                            returned: contracts::read_value::<Vec<Reg>>,
                            inputs: contracts::read_value::<
                                TaskSnapshots,
                            >,
                        },
                    )
                };
                if status != ReadStatus::Success {
                    return status;
                }
                ReadStatus::Success
            }
        }
    };
}

#[cfg(feature = "linker")]
pub(crate) mod function {
    use super::{Native, domain, resources::{Input as ResourceInput, residency}};
    use crate::{
        ast::{ContractKind, ContractPredicate, Target},
        codec::{Decode, Encode, Reader, Result},
        ir::{CallParameter, Reg, Ty},
    };
    use std::collections::{BTreeMap, BTreeSet};


    use super::{NormalizeContract, access, addresses, element_proofs::{ElementProofTree, PrefixFields}, initialization, results};
    use crate::{
        compiled_facts::{ValueIdentity, columns::{ProofRecord, ProofView}, conditions::Condition, contract::Normalizer},
        ir::CallParameterKind,
    };

    pub(crate) trait Model {
        type Borrow: ProofView + addresses::PublicAddressStorage + NormalizeContract + Ord;
        type AddressPositions: Clone + Default + Ord;
        type Ownership: Native + Clone;
        type Place: Clone;
        type Position: Clone;
    }

    type ProofFor<M> = ProofRecord<<M as Model>::Borrow, Option<addresses::Identity<<M as Model>::Borrow>>>;
    type OriginFor<M> = addresses::Origin<<M as Model>::Borrow, <M as Model>::AddressPositions>;
    type ResidencyFor<M> = residency::Residency<residency::Output<ProofFor<M>>>;
    type ResultPrefixes<M> = PrefixFields<<M as Model>::Borrow>;
    type ReturnedFor<M> = results::Returned<ProofFor<M>, <M as Model>::Ownership, <M as Model>::Place, ResidencyFor<M>, ResultPrefixes<M>, <M as Model>::Position>;
    type OwnedValueFor<M> = results::OwnedValue<ProofFor<M>, <M as Model>::Ownership, <M as Model>::Place, ResidencyFor<M>, ResultPrefixes<M>, <M as Model>::Position>;
    type DataFor<M> = results::Data<ProofFor<M>, <M as Model>::Ownership, <M as Model>::Place, ResidencyFor<M>, ResultPrefixes<M>, <M as Model>::Position>;
    type InitializationFor<M> = initialization::Fact<OriginFor<M>, <M as Model>::Borrow, Condition>;
    type PublicAccess<M, Path = Condition> = access::Access<<M as Model>::Borrow, access::PositionAccess<ProofFor<M>>, InitializationFor<M>, Path>;
    type AccessKey<M> = PublicAccess<M, ()>;
    pub(crate) type ModelContract<M> = Contract<ReturnedFor<M>, ProofFor<M>, PublicAccess<M>, InitializationFor<M>>;

    #[derive(Default)]
    #[repr(C)]
    struct PublicParameter {
        ty: Borrowed,
        name: *const u8,
        name_len: usize,
        components: usize,
        dataset: u32,
    }

    #[repr(C)]
    struct PublicValueRegisters {
        ty: Borrowed,
        data: *const Reg,
        count: usize,
        components: usize,
    }

    #[derive(Default)]
    #[repr(C)]
    struct PublicModel {
        value: Slot,
        length: Slot,
        residency: Slot,
        elements: Slot,
        prefixes: Slot,
        stride: Slot,
        offset: Slot,
        payloads: Slot,
        payload_count: usize,
    }

    #[derive(Default)]
    #[repr(C)]
    struct PublicElements { value: Slot, condition: Slot, left: Slot, right: Slot }

    #[repr(C)]
    struct PublicProjectionHost {
        descriptions: Slot,
        root: unsafe extern "C" fn(Slot, usize) -> Slot,
        owned_model: unsafe extern "C" fn(Slot) -> PublicModel,
        dataset_model: unsafe extern "C" fn(Slot) -> PublicModel,
        elements: unsafe extern "C" fn(Slot) -> PublicElements,
        payload: unsafe extern "C" fn(Slot, usize) -> Slot,
        parameter: unsafe extern "C" fn(Borrowed, usize) -> PublicParameter,
        registers: unsafe extern "C" fn(Borrowed) -> PublicValueRegisters,
        component: unsafe extern "C" fn(Borrowed, usize) -> Borrowed,
        scalar: unsafe extern "C" fn(Slot, Reg, Borrowed),
        input_dataset: unsafe extern "C" fn(Slot, Reg, Reg),
        value: unsafe extern "C" fn(Slot, Slot),
        dataset: unsafe extern "C" fn(Slot, Borrowed, Borrowed),
        residency: unsafe extern "C" fn(Slot, Slot),
        prefixes: unsafe extern "C" fn(Slot, Slot),
        condition: unsafe extern "C" fn(Slot, Slot),
    }

    #[repr(C)]
    struct PublicContractFields {
        residency: Slot,
        accesses: Slot,
        initialization: PublicInitializationSpan,
        elements: ElementProofTree,
    }

    #[repr(C)]
    struct PublicContractHost {
        models: PublicProjectionHost,
        initialization: PublicInitializationHost,
        residency: unsafe extern "C" fn(Slot, Slot),
        accesses: unsafe extern "C" fn(Slot, Slot),
        element_proof: unsafe extern "C" fn(Slot, usize, Slot),
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.native_model::project_public_contract"]
        fn project_public_contract(
            roots: Slot, parameters: usize, count: usize, normal: Slot,
            fields: PublicContractFields, host: PublicContractHost,
        );
        #[link_name = "bootstrap.contract_codec::describe_contract_scalar"]
        fn describe_scalar(descriptions: Slot, register: Reg, scalar: Borrowed);
        #[link_name = "bootstrap.contract_codec::describe_contract_input"]
        fn describe_input(descriptions: Slot, root: Reg, length: Reg);
        #[link_name = "bootstrap.contract_codec::describe_contract_length"]
        fn describe_length(descriptions: Slot, root: &ValueIdentity, length: &ValueIdentity);
    }

    type Payloads<M> = Vec<Option<Box<ReturnedFor<M>>>>;

    struct PublicRoots<'a, M: Model> {
        parameters: &'a [CallParameter],
        returned: &'a mut Option<ReturnedFor<M>>,
        written: &'a mut [Option<ReturnedFor<M>>],
    }

    fn slot<T>(value: &mut T) -> Slot { std::ptr::from_mut(value).cast() }

    unsafe extern "C" fn public_root<M: Model>(roots: Slot, index: usize) -> Slot {
        let roots = unsafe { &mut *roots.cast::<PublicRoots<'_, M>>() };
        let root = if index == 0 { &mut *roots.returned } else { &mut roots.written[index - 1] };
        root.as_mut().map_or(std::ptr::null_mut(), slot)
    }

    unsafe extern "C" fn public_owned_model<M: Model>(payload: Slot) -> PublicModel {
        let value = unsafe { &mut *payload.cast::<OwnedValueFor<M>>() };
        PublicModel {
            value: slot(&mut value.value), payloads: slot(&mut value.payloads),
            payload_count: value.payloads.len(), ..Default::default()
        }
    }

    unsafe extern "C" fn public_dataset_model<M: Model>(payload: Slot) -> PublicModel {
        let data = unsafe { &mut *payload.cast::<DataFor<M>>() };
        let (stride, offset) = match &mut data.layout {
            results::DataLayout::Parameter { stride, offset, .. } => (slot(stride), slot(offset)),
            _ => (std::ptr::null_mut(), std::ptr::null_mut()),
        };
        PublicModel {
            value: slot(&mut data.root), length: slot(&mut data.length),
            residency: slot(&mut data.residency), elements: slot(&mut data.elements),
            prefixes: slot(&mut data.prefixes), stride, offset, ..Default::default()
        }
    }

    unsafe extern "C" fn public_elements<M: Model>(elements: Slot) -> PublicElements {
        use results::ElementFacts;
        match unsafe { &mut *elements.cast::<ElementFacts<ReturnedFor<M>>>() } {
            ElementFacts::Unknown => PublicElements::default(),
            ElementFacts::Known(value) => PublicElements { value: slot(value.as_mut()), ..Default::default() },
            ElementFacts::Input(when) | ElementFacts::Cleanup(when) =>
                PublicElements { condition: slot(when), ..Default::default() },
            ElementFacts::Common(left, right) => PublicElements {
                left: slot(left.as_mut()), right: slot(right.as_mut()), ..Default::default()
            },
            ElementFacts::Selected(when, left, right) => PublicElements {
                condition: slot(when.as_mut()), left: slot(left.as_mut()), right: slot(right.as_mut()),
                ..Default::default()
            },
        }
    }

    unsafe extern "C" fn public_payload<M: Model>(payloads: Slot, index: usize) -> Slot {
        let payloads = unsafe { &mut *payloads.cast::<Payloads<M>>() };
        payloads[index].as_deref_mut().map_or(std::ptr::null_mut(), slot)
    }

    unsafe extern "C" fn public_parameter<M: Model>(roots: Borrowed, index: usize) -> PublicParameter {
        let roots = unsafe { &*roots.cast::<PublicRoots<'_, M>>() };
        match &roots.parameters[index].kind {
            CallParameterKind::Value(ty) => PublicParameter {
                ty: std::ptr::from_ref(ty).cast(), name: ty.name.as_ptr(), name_len: ty.name.len(),
                components: ty.components.len(), dataset: u32::from(ty.dataset.is_some()),
            },
            CallParameterKind::Reference { .. } => PublicParameter::default(),
        }
    }

    unsafe extern "C" fn public_registers<M: Model>(value: Borrowed) -> PublicValueRegisters {
        let value = unsafe { &*value.cast::<results::Value<ProofFor<M>>>() };
        PublicValueRegisters {
            ty: std::ptr::from_ref(&value.ty).cast(), data: value.regs.as_ptr(),
            count: value.regs.len(), components: value.ty.components.len(),
        }
    }

    unsafe extern "C" fn public_component(ty: Borrowed, index: usize) -> Borrowed {
        let ty = unsafe { &*ty.cast::<Ty>() };
        std::ptr::from_ref(&ty.components[index].0).cast()
    }

    unsafe extern "C" fn public_value<M: Model>(context: Slot, value: Slot) {
        let normal = unsafe { &mut *context.cast::<Normalizer>() };
        let value = unsafe { &mut *value.cast::<results::Value<ProofFor<M>>>() };
        normal.proof(&mut value.proof);
    }

    unsafe extern "C" fn public_dataset<M: Model>(context: Slot, root: Borrowed, length: Borrowed) {
        let root = unsafe { &*root.cast::<results::Value<ProofFor<M>>>() };
        let length = unsafe { &*length.cast::<results::Value<ProofFor<M>>>() };
        unsafe { describe_length(context, &root.identity(), &length.identity()) };
    }

    unsafe extern "C" fn public_residency<M: Model>(context: Slot, residency: Slot) {
        let normal = unsafe { &mut *context.cast::<Normalizer>() };
        unsafe { &mut *residency.cast::<ResidencyFor<M>>() }.normalize_contract(normal);
    }

    unsafe extern "C" fn public_contract_residency<M: Model>(context: Slot, residency: Slot) {
        let normal = unsafe { &mut *context.cast::<Normalizer>() };
        unsafe { &mut *residency.cast::<residency::Contract<ProofFor<M>>>() }.normalize_contract(normal);
    }

    unsafe extern "C" fn public_prefixes<M: Model>(context: Slot, prefixes: Slot) {
        let normal = unsafe { &mut *context.cast::<Normalizer>() };
        for borrow in unsafe { &mut *prefixes.cast::<PrefixFields<M::Borrow>>() }.values_mut() {
            borrow.normalize_contract(normal);
        }
    }

    unsafe extern "C" fn public_condition(context: Slot, condition: Slot) {
        let normal = unsafe { &mut *context.cast::<Normalizer>() };
        let condition = unsafe { &mut *condition.cast::<Condition>() };
        *condition = normal.condition(condition);
    }

    type Slot = *mut std::ffi::c_void;
    type Borrowed = *const std::ffi::c_void;

    #[derive(Default)]
    #[repr(C)]
    struct PublicInitializationSpan {
        data: Slot,
        count: usize,
        stride: usize,
    }

    impl PublicInitializationSpan {
        fn of<Item>(values: &mut [Item]) -> Self {
            Self {
                data: values.as_mut_ptr().cast(), count: values.len(),
                stride: size_of::<Item>(),
            }
        }
    }

    #[repr(C)]
    struct PublicInitializationFields { origin: Slot, borrow: Slot, condition: Slot }

    #[repr(C)]
    struct PublicInitializationHost {
        project: unsafe extern "C" fn(Slot) -> PublicInitializationFields,
        origin: unsafe extern "C" fn(Slot, Slot),
        borrow: unsafe extern "C" fn(Slot, Slot),
        condition: unsafe extern "C" fn(Slot, Slot),
    }

    impl PublicInitializationHost {
        fn for_model<M: Model>() -> Self { Self {
            project: initialization_fields::<M>, origin: normalize_origin::<M>, borrow: normalize_borrow::<M>,
            condition: public_condition,
        } }
    }

    unsafe extern "C" fn initialization_fields<M: Model>(value: Slot) -> PublicInitializationFields {
        let value = unsafe { &mut *value.cast::<InitializationFor<M>>() };
        let (origin, borrow) = match &mut value.source {
            initialization::Source::Position(origin) => (slot(origin), std::ptr::null_mut()),
            initialization::Source::Task(borrow) => (std::ptr::null_mut(), slot(borrow)),
        };
        PublicInitializationFields { origin, borrow, condition: slot(&mut value.when) }
    }

    unsafe extern "C" fn normalize_origin<M: Model>(normal: Slot, origin: Slot) {
        unsafe { &mut *normal.cast::<Normalizer>() }.origin(unsafe { &mut *origin.cast::<OriginFor<M>>() });
    }

    unsafe extern "C" fn normalize_borrow<M: Model>(normal: Slot, borrow: Slot) {
        unsafe { &mut *borrow.cast::<M::Borrow>() }.normalize_contract(unsafe { &mut *normal.cast::<Normalizer>() });
    }

    unsafe extern "C" fn normalize_proof<M: Model>(normal: Slot, proof: Slot) {
        unsafe { &mut *normal.cast::<Normalizer>() }.proof(unsafe { &mut *proof.cast::<ProofFor<M>>() });
    }

    #[derive(Default)]
    #[repr(C)]
    struct PublicAccessFields {
        resources: Slot,
        borrow: Slot,
        proof: Slot,
        stored: Slot,
        initialized: PublicInitializationSpan,
    }

    unsafe extern "C" fn access_fields<M: Model>(access: Slot) -> PublicAccessFields {
        use super::access::Access;
        match unsafe { &mut *access.cast::<AccessKey<M>>() } {
            Access::Resource { resources, borrows, .. } => PublicAccessFields {
                resources: slot(resources), borrow: slot(borrows), ..Default::default()
            },
            Access::Position { borrows, position, .. } => PublicAccessFields {
                borrow: slot(borrows), proof: position.written.as_mut().map_or(std::ptr::null_mut(), slot),
                ..Default::default()
            },
            Access::Memory { borrows, .. } | Access::Dataset { borrows, .. } =>
                PublicAccessFields { borrow: slot(borrows), ..Default::default() },
            Access::Initialized { borrows, initialized, .. } => PublicAccessFields {
                borrow: slot(borrows), initialized: PublicInitializationSpan::of(initialized), ..Default::default()
            },
            Access::Stored { borrows, value, .. } => PublicAccessFields {
                borrow: slot(borrows), stored: slot(value), ..Default::default()
            },
        }
    }

    #[repr(C)]
    struct AccessGroup<M: Model> {
        key: AccessKey<M>,
        condition: Condition,
    }

    #[repr(C)]
    struct AccessGroupRow<M: Model> {
        links: [usize; 4],
        group: AccessGroup<M>,
    }

    #[repr(C)]
    struct AccessGroupHost {
        context: Slot,
        normal: Slot,
        initialization: PublicInitializationHost,
        next: unsafe extern "C" fn(Slot) -> Slot,
        project: unsafe extern "C" fn(Slot) -> PublicAccessFields,
        proof: unsafe extern "C" fn(Slot, Slot),
        compare: unsafe extern "C" fn(Borrowed, Borrowed) -> i32,
        seed: unsafe extern "C" fn(Slot, Slot, Slot),
        merge: unsafe extern "C" fn(Slot, Slot, Slot),
        emit: unsafe extern "C" fn(Slot, Slot),
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.contract_codec::group_public_access_conditions"]
        fn group_public_access_conditions(stride: usize, host: AccessGroupHost);
    }

    struct AccessGrouping<'a, M: Model> {
        input: std::collections::btree_set::IntoIter<PublicAccess<M>>,
        output: &'a mut BTreeSet<PublicAccess<M>>,
        current: Option<AccessGroup<M>>,
    }

    impl<M: Model> AccessGrouping<'_, M> {
        unsafe extern "C" fn next(context: Slot) -> Slot {
            let state = unsafe { &mut *context.cast::<Self>() };
            let Some(access) = state.input.next() else { return std::ptr::null_mut(); };
            let (key, condition) = access.replace_when(());
            slot(&mut state.current.insert(AccessGroup { key, condition }).key)
        }

        unsafe extern "C" fn compare(access: Borrowed, entry: Borrowed) -> i32 {
            unsafe { (&*access.cast::<AccessKey<M>>()).cmp(&(*entry.cast::<AccessGroup<M>>()).key) as i32 }
        }

        unsafe extern "C" fn seed(context: Slot, normal: Slot, entry: Slot) {
            let state = unsafe { &mut *context.cast::<Self>() };
            let normal = unsafe { &mut *normal.cast::<Normalizer>() };
            let mut group = state.current.take().unwrap();
            group.condition = normal.condition(&group.condition);
            unsafe { entry.cast::<AccessGroup<M>>().write(group) };
        }

        unsafe extern "C" fn merge(context: Slot, normal: Slot, entry: Slot) {
            let state = unsafe { &mut *context.cast::<Self>() };
            let normal = unsafe { &mut *normal.cast::<Normalizer>() };
            let AccessGroup { condition, .. } = state.current.take().unwrap();
            let group = unsafe { &mut *entry.cast::<AccessGroup<M>>() };
            group.condition = normal.union(&group.condition, &condition);
        }

        unsafe extern "C" fn emit(context: Slot, entry: Slot) {
            let state = unsafe { &mut *context.cast::<Self>() };
            let AccessGroup { key, condition } = unsafe { entry.cast::<AccessGroup<M>>().read() };
            state.output.insert(key.replace_when(condition).0);
        }
    }

    fn accesses<M: Model>(values: &mut BTreeSet<PublicAccess<M>>, normal: &mut Normalizer) {
        let stride = const {
            assert!(align_of::<AccessGroup<M>>() <= 16);
            assert!(std::mem::offset_of!(AccessGroupRow<M>, group) == 32);
            size_of::<AccessGroupRow<M>>()
        };
        let mut grouping = AccessGrouping::<M> { input: std::mem::take(values).into_iter(), output: values, current: None };
        let host = AccessGroupHost {
            context: slot(&mut grouping), normal: slot(normal), initialization: PublicInitializationHost::for_model::<M>(),
            next: AccessGrouping::<M>::next, project: access_fields::<M>, proof: normalize_proof::<M>,
            compare: AccessGrouping::<M>::compare, seed: AccessGrouping::<M>::seed,
            merge: AccessGrouping::<M>::merge, emit: AccessGrouping::<M>::emit,
        };
        unsafe { group_public_access_conditions(stride, host) };
    }

    unsafe extern "C" fn public_accesses<M: Model>(normal: Slot, access: Slot) {
        accesses::<M>(unsafe { &mut *access.cast::<BTreeSet<PublicAccess<M>>>() },
            unsafe { &mut *normal.cast::<Normalizer>() });
    }

    unsafe extern "C" fn public_domain_proof<M: Model>(normal: Slot, _: usize, proof: Slot) {
        unsafe { normalize_proof::<M>(normal, proof) };
    }

    struct Projection<M: Model> {
        returned: Option<ReturnedFor<M>>,
        written: Vec<Option<ReturnedFor<M>>>,
        residency: residency::Contract<ProofFor<M>>,
        view_access: Option<BTreeSet<PublicAccess<M>>>,
        initialized: Option<Vec<InitializationFor<M>>>,
        domain: Option<domain::Interface<ProofFor<M>>>,
    }

    pub(crate) fn encode_contract<M: Model>(original: &ModelContract<M>, writer: &mut crate::codec::Writer) {
        let projection = Projection::<M> {
            returned: original.returned.clone(),
            written: original.written.clone(),
            residency: original.residency.clone(),
            view_access: original.view_access.clone(),
            initialized: original.initialization.clone(),
            domain: original.domain.clone(),
        };
        encode_projection::<M>(original, projection, writer);
    }

    pub(crate) fn canonical_bytes<M: Model>(mut contract: ModelContract<M>) -> Vec<u8> {
        let projection = Projection::<M> {
            returned: contract.returned.take(),
            written: std::mem::take(&mut contract.written),
            residency: std::mem::take(&mut contract.residency),
            view_access: contract.view_access.take(),
            initialized: contract.initialization.take(),
            domain: contract.domain.take(),
        };
        let mut writer = crate::codec::Writer::default();
        encode_projection::<M>(&contract, projection, &mut writer);
        writer.0
    }

    fn encode_projection<M: Model>(original: &ModelContract<M>, projection: Projection<M>, writer: &mut crate::codec::Writer) {
        let Projection {
            mut returned, mut written, mut residency, mut view_access, mut initialized, mut domain,
        } = projection;
        let mut normal = Normalizer::new();
        let count = written.len() + 1;
        let mut roots = PublicRoots::<M> { parameters: &original.parameters, returned: &mut returned, written: &mut written };
        let normal_slot = slot(&mut normal);
        let models = PublicProjectionHost {
            descriptions: unsafe { Normalizer::descriptions(normal_slot.cast()) },
            root: public_root::<M>, owned_model: public_owned_model::<M>, dataset_model: public_dataset_model::<M>,
            elements: public_elements::<M>, payload: public_payload::<M>,
            parameter: public_parameter::<M>, registers: public_registers::<M>, component: public_component,
            scalar: describe_scalar, input_dataset: describe_input, value: public_value::<M>,
            dataset: public_dataset::<M>, residency: public_residency::<M>,
            prefixes: public_prefixes::<M>, condition: public_condition,
        };
        let fields = PublicContractFields {
            residency: slot(&mut residency),
            accesses: view_access.as_mut().map_or(std::ptr::null_mut(), slot),
            initialization: initialized.as_deref_mut().map_or_else(Default::default, PublicInitializationSpan::of),
            elements: domain.as_mut().map_or_else(Default::default,
                |domain| ElementProofTree::borrowed_mut(&mut domain.elements)),
        };
        let host = PublicContractHost {
            models, initialization: PublicInitializationHost::for_model::<M>(),
            residency: public_contract_residency::<M>, accesses: public_accesses::<M>,
            element_proof: public_domain_proof::<M>,
        };
        unsafe { project_public_contract(slot(&mut roots), original.parameters.len(), count, normal_slot, fields, host) };
        drop(normal);
        unsafe{ModelContract::<M>::write_public(writer,&original.parameters,&original.result,&original.inputs,&original.element_inputs,&returned,&written,&original.requires,&original.target,&original.frame,&original.fallible,&domain,&residency,view_access.as_ref().unwrap(),initialized.as_ref().unwrap());}
    }

    #[derive(Clone)]
    pub(crate) struct Contract<Returned, Proof, ViewAccess, Initialization> {
        pub(crate) parameters: Vec<CallParameter>,
        pub(crate) result: Option<Ty>,
        pub(crate) inputs: Vec<Reg>,
        pub(crate) element_inputs:BTreeMap<ResourceInput,(usize,usize)>,
        pub(crate) returned: Option<Returned>,
        pub(crate) written: Vec<Option<Returned>>,
        pub(crate) requires: BTreeSet<(ContractKind, ContractPredicate)>,
        pub(crate) target: Target,
        pub(crate) frame: bool,
        pub(crate) fallible: bool,
        pub(crate) domain: Option<domain::Interface<Proof>>,
        pub(crate) residency: residency::Contract<Proof>,
        pub(crate) view_access:Option<BTreeSet<ViewAccess>>,
        pub(crate) initialization:Option<Vec<Initialization>>,
    }

    impl<Returned: Native, Proof: Native + Encode + Clone, ViewAccess: Native + Ord, Initialization: Native> Decode for Contract<Returned, Proof, ViewAccess, Initialization> {
        fn decode(reader: &mut Reader<'_>) -> Result<Self> { super::decode(reader) }
    }

    const _: () = {
        use crate::codec::ReadStatus;
        use crate::codec::contracts::{
            self, Bytes, Native, Read as ReadCallback, Slot, Write as WriteCallback,
        };

        #[repr(C)]
        struct Fields {
            parameters: Slot,
            result: Slot,
            element_inputs: Slot,
            returned: Slot,
            written: Slot,
            requires: Slot,
            domain: Slot,
            residency: Slot,
            view_access: Slot,
            initialization: Slot,
        }

        #[repr(C)]
        struct Registers {
            values: *const Reg,
            count: usize,
        }

        #[repr(C)]
        struct InputRegisters {
            owner: Slot,
            count: usize,
        }

        #[repr(C)]
        struct Entry {
            target: Target,
            frame: u8,
            fallible: u8,
        }

        #[repr(C)]
        struct Writer {
            parameters: WriteCallback,
            result: WriteCallback,
            element_inputs: WriteCallback,
            returned: WriteCallback,
            written: WriteCallback,
            requires: WriteCallback,
            domain: WriteCallback,
            residency: WriteCallback,
            view_access: WriteCallback,
            initialization: WriteCallback,
        }

        #[repr(C)]
        struct Reader {
            parameters: ReadCallback,
            result: ReadCallback,
            element_inputs: ReadCallback,
            returned: ReadCallback,
            written: ReadCallback,
            requires: ReadCallback,
            domain: ReadCallback,
            residency: ReadCallback,
            view_access: ReadCallback,
            initialization: ReadCallback,
            reserve_inputs: unsafe extern "C" fn(Slot, usize) -> *mut Reg,
        }

        type Append = unsafe extern "C" fn(Slot, *const u8, usize);

        unsafe extern "C" fn reserve_inputs(output: Slot, count: usize) -> *mut Reg {
            let registers = unsafe { &mut *output.cast::<Vec<Reg>>() };
            registers.reserve_exact(count);
            registers.as_mut_ptr()
        }

        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_write_ordinary_contract"]
            fn write(output: Slot, fields: Fields, inputs: Registers, entry: Entry, host: Writer, append: Append);

            #[link_name = "bootstrap.contract_codec::contract_read_ordinary_contract"]
            fn read(
                context: Slot, input: Bytes, position: *mut usize, fields: Fields,
                registrations: &mut InputRegisters, entry: &mut Entry, host: Reader,
            ) -> ReadStatus;
        }

        impl<Returned: Native, Proof: Native + Encode + Clone, ViewAccess: Native + Ord, Initialization: Native> Contract<Returned, Proof, ViewAccess, Initialization> {
            pub(crate) unsafe fn write_public(
                output: *mut crate::codec::Writer,
                parameters: &Vec<CallParameter>,
                result: &Option<Ty>,
                inputs: &[Reg],
                element_inputs: &BTreeMap<ResourceInput, (usize, usize)>,
                returned: &Option<Returned>,
                written: &Vec<Option<Returned>>,
                requires: &BTreeSet<(ContractKind, ContractPredicate)>,
                target: &Target,
                frame: &bool,
                fallible: &bool,
                domain: &Option<domain::Interface<Proof>>,
                residency: &residency::Contract<Proof>,
                view_access: &BTreeSet<ViewAccess>,
                initialization: &Vec<Initialization>,
            ) {
                unsafe {
                    write(
                        output.cast(),
                        Fields {
                            parameters: contracts::address(parameters).cast_mut(),
                            result: contracts::address(result).cast_mut(),
                            element_inputs: contracts::address(element_inputs).cast_mut(),
                            returned: contracts::address(returned).cast_mut(),
                            written: contracts::address(written).cast_mut(),
                            requires: contracts::address(requires).cast_mut(),
                            domain: contracts::address(domain).cast_mut(),
                            residency: contracts::address(residency).cast_mut(),
                            view_access: contracts::address(view_access).cast_mut(),
                            initialization: contracts::address(initialization).cast_mut(),
                        },
                        Registers { values: inputs.as_ptr(), count: inputs.len() },
                        Entry { target: *target, frame: u8::from(*frame), fallible: u8::from(*fallible) },
                        Writer {
                            parameters: contracts::write_value::<Vec<CallParameter>>,
                            result: contracts::write_value::<Option<Ty>>,
                            element_inputs: contracts::write_value::<BTreeMap<ResourceInput, (usize, usize)>>,
                            returned: contracts::write_value::<Option<Returned>>,
                            written: contracts::write_value::<Vec<Option<Returned>>>,
                            requires: contracts::write_value::<BTreeSet<(ContractKind, ContractPredicate)>>,
                            domain: contracts::write_value::<Option<domain::Interface<Proof>>>,
                            residency: contracts::write_value::<residency::Contract<Proof>>,
                            view_access: contracts::write_value::<BTreeSet<ViewAccess>>,
                            initialization: contracts::write_value::<Vec<Initialization>>,
                        },
                        contracts::append,
                    )
                }
            }
        }

        impl<Returned: Native, Proof: Native + Encode + Clone, ViewAccess: Native + Ord, Initialization: Native> Native for Contract<Returned, Proof, ViewAccess, Initialization> {
            fn empty() -> Self {
                Self {
                    parameters: <Vec<CallParameter> as Native>::empty(),
                    result: <Option<Ty> as Native>::empty(),
                    inputs: <Vec<Reg> as Native>::empty(),
                    element_inputs: <BTreeMap<ResourceInput, (usize, usize)> as Native>::empty(),
                    returned: <Option<Returned> as Native>::empty(),
                    written: <Vec<Option<Returned>> as Native>::empty(),
                    requires: <BTreeSet<(ContractKind, ContractPredicate)> as Native>::empty(),
                    target: <Target as Native>::empty(),
                    frame: <bool as Native>::empty(),
                    fallible: <bool as Native>::empty(),
                    domain: <Option<domain::Interface<Proof>> as Native>::empty(),
                    residency: <residency::Contract<Proof> as Native>::empty(),
                    view_access: Some(<BTreeSet<ViewAccess> as Native>::empty()),
                    initialization: Some(<Vec<Initialization> as Native>::empty()),
                }
            }
            unsafe fn write(&self, output: Slot) {
                unsafe {
                    Self::write_public(output.cast(), &self.parameters, &self.result, &self.inputs,
                        &self.element_inputs, &self.returned, &self.written, &self.requires, &self.target,
                        &self.frame, &self.fallible, &self.domain, &self.residency,
                        self.view_access.as_ref().unwrap(), self.initialization.as_ref().unwrap());
                }
            }

            unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                let mut decoded = Self::empty();
                let mut inputs = InputRegisters { owner: contracts::slot(&mut decoded.inputs), count: 0 };
                let mut entry = Entry { target: Target::Compute, frame: 0, fallible: 0 };
                let (input, position) = unsafe { contracts::input(context) };
                let status = unsafe {
                    read(
                        context, input, position,
                        Fields {
                            parameters: contracts::slot(&mut decoded.parameters),
                            result: contracts::slot(&mut decoded.result),
                            element_inputs: contracts::slot(&mut decoded.element_inputs),
                            returned: contracts::slot(&mut decoded.returned),
                            written: contracts::slot(&mut decoded.written),
                            requires: contracts::slot(&mut decoded.requires),
                            domain: contracts::slot(&mut decoded.domain),
                            residency: contracts::slot(&mut decoded.residency),
                            view_access: contracts::slot(decoded.view_access.as_mut().unwrap()),
                            initialization: contracts::slot(decoded.initialization.as_mut().unwrap()),
                        },
                        &mut inputs,
                        &mut entry,
                        Reader {
                            parameters: contracts::read_value::<Vec<CallParameter>>,
                            result: contracts::read_value::<Option<Ty>>,
                            element_inputs: contracts::read_value::<BTreeMap<ResourceInput, (usize, usize)>>,
                            returned: contracts::read_value::<Option<Returned>>,
                            written: contracts::read_value::<Vec<Option<Returned>>>,
                            requires: contracts::read_value::<BTreeSet<(ContractKind, ContractPredicate)>>,
                            domain: contracts::read_value::<Option<domain::Interface<Proof>>>,
                            residency: contracts::read_value::<residency::Contract<Proof>>,
                            view_access: contracts::read_value::<BTreeSet<ViewAccess>>,
                            initialization: contracts::read_value::<Vec<Initialization>>,
                            reserve_inputs,
                        },
                    )
                };
                if status == ReadStatus::Success {
                    // The B reader fills exactly these registers before publishing the count.
                    unsafe { decoded.inputs.set_len(inputs.count) };
                    decoded.target = entry.target;
                    decoded.frame = entry.frame != 0;
                    decoded.fallible = entry.fallible != 0;
                    *output = decoded;
                }
                status
            }
        }
    };
}

#[cfg(feature = "linker")]
pub(crate) mod compiled_function {
    use super::{
        Native, NormalizeContract, Slot,
        addresses::{self, PublicAddressStorage},
        borrow::{self, CompiledSources, PublishedRelation, TaskCompletion, storage::{BorrowEdgeKey, EdgeTree}},
        element_proofs::PrefixFields,
        function, relation, resources::residency, results, task_guard,
    };
    use crate::{
        codec::ReadStatus,
        compiled_facts::{columns::{ProofColumnElement, ProofRecord, ProofView}, contract::Normalizer},
    };
    use std::sync::Arc;

    #[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
    struct Borrow(EdgeTree<Source>);

    impl Default for Borrow {
        fn default() -> Self { Self(EdgeTree::new()) }
    }

    type Origin = addresses::Origin<Borrow, ()>;
    type Relation = relation::Graph<Borrow, Origin, (), ()>;
    type Identity = addresses::Identity<Borrow>;
    type Proof = ProofRecord<Borrow, Option<Identity>>;
    type Residency = residency::Residency<residency::Output<Proof>>;
    type Ownership = results::Ownership<std::convert::Infallible>;
    type Returned = results::Returned<Proof, Ownership, (), Residency, PrefixFields<Borrow>, ()>;
    type Guard = task_guard::Guard<Borrow, Returned, Proof>;
    type Source = borrow::Source<Borrow, Origin, Relation, Guard, TaskCompletion<Borrow>>;
    struct Model;
    impl function::Model for Model {
        type Borrow = Borrow;
        type AddressPositions = ();
        type Ownership = Ownership;
        type Place = ();
        type Position = ();
    }

    type Contract = function::ModelContract<Model>;

    pub(crate) fn read_function_contract(bytes: &[u8], same_producer: bool) -> crate::codec::Result<Vec<u8>> {
        use crate::codec::Decode;
        if bytes.is_empty() {
            return Ok(Vec::new());
        }
        let contract = Contract::from_bytes(bytes)?;
        if same_producer {
            Ok(bytes.to_vec())
        } else {
            Ok(function::canonical_bytes::<Model>(contract))
        }
    }

    impl Copy for Ownership {}
    impl Clone for Ownership {
        fn clone(&self) -> Self { *self }
    }

    unsafe impl BorrowEdgeKey for Source {}
    unsafe impl ProofColumnElement for Borrow {}

    impl ProofView for Borrow {
        fn has_compiled_sources(&self) -> bool { !self.0.is_empty() }
    }

    impl CompiledSources<Source> for Borrow {
        fn compiled_sources(&mut self) -> &mut EdgeTree<Source> { &mut self.0 }
    }

    impl Native for Borrow {
        fn empty() -> Self { Self::default() }
        unsafe fn write(&self, output: Slot) {
            unsafe { self.0.write(output) };
        }
        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            unsafe { Native::read(context, &mut output.0) }
        }
    }

    impl NormalizeContract for Borrow {
        fn normalize_contract(&mut self, normal: &mut Normalizer) {
            borrow::normalize_public_borrow(self, normal);
        }
    }

    impl PublicAddressStorage for Borrow {
        fn public_address_storage(&self) -> Self { self.clone() }
    }

    impl relation::CompiledEpoch for () {
        fn input() -> Self {}
    }

    impl PublishedRelation for Relation {
        fn publish_from(graph: &Arc<Self>, root: usize) -> (Arc<Self>, usize) { (Arc::clone(graph), root) }
        fn has_root(&self, root: usize) -> bool { root < self.nodes.len() }
    }
}

#[cfg(feature = "linker")]
pub(crate) mod relation {
    use crate::{
        codec::{Decode, Encode, Reader, Result, Writer},
        compiled_facts::{Selector, conditions::{Condition, RelationPath}},
    };
    use std::{collections::BTreeSet, ptr};
    use super::{Address as Borrowed, Native, Slot};

    pub(crate) trait CompiledEpoch {
        fn input() -> Self;
    }

    use super::NormalizeContract;
    use crate::compiled_facts::contract::Normalizer;

    #[repr(C)]
    struct RelationValueOps {
        node: unsafe extern "C" fn(Slot, usize) -> usize,
        edge: unsafe extern "C" fn(Slot, usize, usize),
        frame: unsafe extern "C" fn(Slot, usize) -> usize,
        write: unsafe extern "C" fn(Slot, usize, usize),
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.compiled_relation::normalize_relation_values"]
        fn normalize_relation_values(context: Slot, nodes: usize, frames: usize, ops: RelationValueOps);
    }

    struct NormalizeRelation<'a, Borrow, Origin, Epoch, Inputs> {
        graph: &'a mut Graph<Borrow, Origin, Epoch, Inputs>,
        normal: &'a mut Normalizer,
    }

    impl<Borrow: NormalizeContract, Origin: NormalizeContract, Epoch, Inputs>
        NormalizeRelation<'_, Borrow, Origin, Epoch, Inputs> {
        const OPS: RelationValueOps = RelationValueOps {
            node: Self::node, edge: Self::edge, frame: Self::frame, write: Self::write,
        };

        unsafe extern "C" fn node(context: Slot, index: usize) -> usize {
            let scope = unsafe { &mut *context.cast::<Self>() };
            let node = &mut scope.graph.nodes[index];
            node.seeds.normalize_contract(scope.normal);
            node.edges.len()
        }

        unsafe extern "C" fn edge(context: Slot, node: usize, index: usize) {
            let scope = unsafe { &mut *context.cast::<Self>() };
            let edge = &mut scope.graph.nodes[node].edges[index];
            edge.when = RelationPath::Cases(scope.normal.condition(&edge.when.condition()));
            if let Op::Position(position) = &mut edge.op {
                position.normalize_contract(scope.normal);
            }
        }

        unsafe extern "C" fn frame(context: Slot, index: usize) -> usize {
            let scope = unsafe { &*context.cast::<Self>() };
            scope.graph.frames[index].writes.len()
        }

        unsafe extern "C" fn write(context: Slot, frame: usize, index: usize) {
            let scope = unsafe { &mut *context.cast::<Self>() };
            let write = &mut scope.graph.frames[frame].writes[index];
            write.when = scope.normal.condition(&write.when);
        }
    }


    impl<Borrow: NormalizeContract, Origin: NormalizeContract, Epoch, Inputs> NormalizeContract
        for Graph<Borrow, Origin, Epoch, Inputs> {
        fn normalize_contract(&mut self, normal: &mut Normalizer) {
            let nodes = self.nodes.len();
            let frames = self.frames.len();
            let mut scope = NormalizeRelation { graph: self, normal };
            unsafe { normalize_relation_values(ptr::from_mut(&mut scope).cast(), nodes, frames, NormalizeRelation::<Borrow, Origin, Epoch, Inputs>::OPS) };
        }
    }

    #[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
    pub(crate) enum Op<Origin, Epoch> {
        Identity,
        Position(Origin),
        Initial { origin: Origin, frame: Option<usize> },
        Read { word: u32, epoch: Epoch, frame: Option<usize> },
        Element { fields: Vec<usize>, index: Option<Selector> },
        Projection(Vec<usize>),
        Resources,
        Owners,
        Select(Vec<Option<Selector>>),
    }

    #[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
    pub(crate) struct Edge<Origin, Epoch> {
        pub(crate) from: usize,
        pub(crate) op: Op<Origin, Epoch>,
        pub(crate) when: RelationPath,
    }

    #[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
    pub(crate) struct Node<Borrow, Origin, Epoch> {
        pub(crate) seeds: Borrow,
        pub(crate) edges: Vec<Edge<Origin, Epoch>>,
    }

    impl<Borrow: Default, Origin, Epoch> Default for Node<Borrow, Origin, Epoch> {
        fn default() -> Self { Self { seeds: Borrow::default(), edges: Vec::new() } }
    }

    #[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
    pub(crate) struct Write {
        pub(crate) target: usize,
        pub(crate) fields: Option<Vec<(u32, usize)>>,
        pub(crate) when: Condition,
    }

    #[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
    pub(crate) struct Frame {
        pub(crate) parent: Option<usize>,
        pub(crate) writes: Vec<Write>,
    }

    #[derive(Clone)]
    pub(crate) struct Graph<Borrow, Origin, Epoch, Inputs> {
        pub(crate) nodes: Vec<Node<Borrow, Origin, Epoch>>,
        pub(crate) variables: BTreeSet<usize>,
        pub(crate) frames: Vec<Frame>,
        pub(crate) inputs: Inputs,
    }

    impl<Borrow, Origin, Epoch, Inputs: Default> Default for Graph<Borrow, Origin, Epoch, Inputs> {
        fn default() -> Self {
            Self { nodes: Vec::new(), variables: BTreeSet::new(), frames: Vec::new(), inputs: Inputs::default() }
        }
    }

    #[repr(C)]
    struct GraphOrderOperand {
        graph: Borrowed,
        nodes: usize,
        frames: usize,
    }

    #[repr(u32)]
    enum GraphOrderPart { Node, Variables, Frame, Inputs }

    #[repr(u32)]
    enum GraphOrderMode { Full, Prefix }

    unsafe extern "C" {
        #[link_name = "bootstrap.compiled_relation::compare_graph"]
        fn compare_graph(
            left: GraphOrderOperand,
            right: GraphOrderOperand,
            mode: GraphOrderMode,
            item: unsafe extern "C" fn(Borrowed, Borrowed, GraphOrderPart, usize) -> i32,
        ) -> i32;
    }

    impl<Borrow: Ord, Origin: Ord, Epoch: Ord, Inputs: Ord> Graph<Borrow, Origin, Epoch, Inputs> {
        pub(crate) fn extension(&self, other: &Self) -> bool {
            unsafe { compare_graph(self.order_operand(), other.order_operand(), GraphOrderMode::Prefix, Self::equal_item) == 0 }
        }

        fn order_operand(&self) -> GraphOrderOperand {
            GraphOrderOperand { graph: ptr::from_ref(self).cast(), nodes: self.nodes.len(), frames: self.frames.len() }
        }

        unsafe extern "C" fn equal_item(left: Borrowed, right: Borrowed, part: GraphOrderPart, index: usize) -> i32 {
            let (left, right) = unsafe { (&*left.cast::<Self>(), &*right.cast::<Self>()) };
            let equal = match part {
                GraphOrderPart::Node => left.nodes[index] == right.nodes[index],
                GraphOrderPart::Variables => left.variables == right.variables,
                GraphOrderPart::Frame => left.frames[index] == right.frames[index],
                GraphOrderPart::Inputs => left.inputs == right.inputs,
            };
            i32::from(!equal)
        }

        unsafe extern "C" fn order_item(left: Borrowed, right: Borrowed, part: GraphOrderPart, index: usize) -> i32 {
            let (left, right) = unsafe { (&*left.cast::<Self>(), &*right.cast::<Self>()) };
            let order = match part {
                GraphOrderPart::Node => left.nodes[index].cmp(&right.nodes[index]),
                GraphOrderPart::Variables => left.variables.cmp(&right.variables),
                GraphOrderPart::Frame => left.frames[index].cmp(&right.frames[index]),
                GraphOrderPart::Inputs => left.inputs.cmp(&right.inputs),
            };
            order as i32
        }
    }

    impl<Borrow: Ord, Origin: Ord, Epoch: Ord, Inputs: Ord> PartialEq for Graph<Borrow, Origin, Epoch, Inputs> {
        fn eq(&self, other: &Self) -> bool {
            unsafe { compare_graph(self.order_operand(), other.order_operand(), GraphOrderMode::Full, Self::equal_item) == 0 }
        }
    }

    impl<Borrow: Ord, Origin: Ord, Epoch: Ord, Inputs: Ord> Eq for Graph<Borrow, Origin, Epoch, Inputs> {}

    impl<Borrow: Ord, Origin: Ord, Epoch: Ord, Inputs: Ord> PartialOrd for Graph<Borrow, Origin, Epoch, Inputs> {
        fn partial_cmp(&self, other: &Self) -> Option<std::cmp::Ordering> { Some(self.cmp(other)) }
    }

    impl<Borrow: Ord, Origin: Ord, Epoch: Ord, Inputs: Ord> Ord for Graph<Borrow, Origin, Epoch, Inputs> {
        fn cmp(&self, other: &Self) -> std::cmp::Ordering {
            unsafe { compare_graph(self.order_operand(), other.order_operand(), GraphOrderMode::Full, Self::order_item) }.cmp(&0)
        }
    }

    #[derive(Clone, Copy)]
    #[repr(C)]
    pub(crate) struct WalkSlice { pub(crate) data: Borrowed, pub(crate) count: usize }
    impl WalkSlice {
        pub(crate) fn of<T>(values: &[T]) -> Self { Self { data: values.as_ptr().cast(), count: values.len() } }

        pub(crate) fn optional<T>(values: Option<&[T]>) -> Self {
            values.map_or(Self { data: ptr::null(), count: 0 }, Self::of)
        }
    }

    #[repr(C)]
    pub(crate) struct WalkEdge {
        pub(crate) source: usize,
        pub(crate) frame: usize,
        pub(crate) read: u32,
        pub(crate) captures: WalkSlice,
    }
    #[repr(C)]
    pub(crate) struct WalkFrame { pub(crate) parent: usize, pub(crate) writes: WalkSlice }
    #[repr(C)]
    pub(crate) struct WalkWrite { pub(crate) target: usize, pub(crate) fields: WalkSlice }

    #[repr(C)]
    pub(crate) struct RelationSource {
        pub(crate) edges: unsafe extern "C" fn(Borrowed, usize) -> WalkSlice,
        pub(crate) edge: unsafe extern "C" fn(Borrowed, usize) -> WalkEdge,
        pub(crate) frame: unsafe extern "C" fn(Borrowed, usize) -> WalkFrame,
        pub(crate) write: unsafe extern "C" fn(Borrowed, usize) -> WalkWrite,
        pub(crate) field: unsafe extern "C" fn(Borrowed, usize) -> usize,
    }

    #[repr(C)]
    pub(crate) struct WalkLimits { pub(crate) nodes: usize, pub(crate) frames: usize }

    #[repr(C)]
    pub(crate) struct PlanNode {
        pub(crate) first: usize,
        pub(crate) end: usize,
        pub(crate) flags: u64,
        pub(crate) slot: usize,
    }

    #[derive(Clone, Copy)]
    #[repr(C)]
    pub(crate) struct PlanInput {
        pub(crate) rows: *mut PlanNode,
        pub(crate) dependencies: Borrowed,
        pub(crate) count: usize,
    }

    #[derive(Clone, Copy)]
    #[repr(C)]
    pub(crate) struct PlanWorkspace {
        pub(crate) states: Slot,
        pub(crate) users: Slot,
        pub(crate) ready: Slot,
    }

    #[derive(Clone, Copy)]
    #[repr(C)]
    pub(crate) struct EvaluationPlan {
        pub(crate) graph: PlanInput,
        pub(crate) work: PlanWorkspace,
        pub(crate) schedule_flags: *const u8,
        pub(crate) inputs: Slot,
        pub(crate) ordinary: usize,
        pub(crate) values: Slot,
        pub(crate) stride: usize,
        pub(crate) value_count: usize,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.compiled_relation::prepare_relation_plan"]
        pub(crate) fn prepare_relation_plan(
            graph: Borrowed, limits: WalkLimits, root: usize, stride: usize, source: RelationSource,
            variable: unsafe extern "C" fn(Borrowed, usize) -> u32,
        ) -> EvaluationPlan;
        #[link_name = "bootstrap.compiled_relation::release_relation_plan"]
        pub(crate) fn release_relation_plan(plan: EvaluationPlan, release: unsafe extern "C" fn(Slot));
        #[link_name = "bootstrap.compiled_relation::count_acyclic"]
        fn count_acyclic(input: PlanInput, work: PlanWorkspace) -> usize;
    }

    pub(crate) unsafe extern "C" fn walk_edge<Origin, Epoch>(edges: Borrowed, index: usize) -> WalkEdge {
        let edge = unsafe { &*edges.cast::<Edge<Origin, Epoch>>().add(index) };
        let (frame, read) = match edge.op {
            Op::Read { frame, .. } => (frame, 1),
            Op::Initial { frame, .. } => (frame, 0),
            _ => (None, 0),
        };
        WalkEdge {
            source: edge.from, frame: frame.unwrap_or(usize::MAX), read, captures: WalkSlice::optional::<()>(None),
        }
    }

    pub(crate) unsafe extern "C" fn walk_write(writes: Borrowed, index: usize) -> WalkWrite {
        let write = unsafe { &*writes.cast::<Write>().add(index) };
        WalkWrite { target: write.target, fields: WalkSlice::of(write.fields.as_deref().unwrap_or_default()) }
    }

    pub(crate) unsafe extern "C" fn walk_field(fields: Borrowed, index: usize) -> usize {
        unsafe { (*fields.cast::<(u32, usize)>().add(index)).1 }
    }


    impl<Borrow, Origin, Epoch, Inputs> Graph<Borrow, Origin, Epoch, Inputs> {
        fn valid_indices(&self) -> bool {
            let nodes = self.nodes.len();
            let frames = self.frames.len();
            nodes != 0
                && self.variables.iter().all(|id| *id < nodes)
                && self.nodes.iter().all(|node| node.edges.iter().all(|edge| {
                    edge.from < nodes
                        && !matches!(&edge.op, Op::Read { frame: Some(frame), .. }
                            | Op::Initial { frame: Some(frame), .. } if *frame >= frames)
                }))
                && self.frames.iter().enumerate().all(|(index, frame)| {
                    frame.parent.is_none_or(|parent| parent < index) && frame.writes.iter().all(|write| {
                        write.target < nodes && write.fields.iter().flatten().all(|(_, value)| *value < nodes)
                    })
                })
        }

        unsafe extern "C" fn validation_edges(graph: Borrowed, node: usize) -> WalkSlice {
            let graph = unsafe { &*graph.cast::<Self>() };
            WalkSlice::of(&graph.nodes[node].edges)
        }

        unsafe extern "C" fn validation_frame(graph: Borrowed, frame: usize) -> WalkFrame {
            let graph = unsafe { &*graph.cast::<Self>() };
            let frame = &graph.frames[frame];
            WalkFrame { parent: frame.parent.unwrap_or(usize::MAX), writes: WalkSlice::of(&frame.writes) }
        }

        unsafe extern "C" fn validation_variable(graph: Borrowed, node: usize) -> u32 {
            let graph = unsafe { &*graph.cast::<Self>() };
            u32::from(graph.variables.contains(&node))
        }

        fn acyclic(&self) -> bool {
            let source = RelationSource {
                edges: Self::validation_edges, edge: walk_edge::<Origin, Epoch>, frame: Self::validation_frame,
                write: walk_write, field: walk_field,
            };
            let limits = WalkLimits { nodes: self.nodes.len(), frames: self.frames.len() };
            unsafe {
                let plan = prepare_relation_plan(ptr::from_ref(self).cast(), limits, usize::MAX,
                    size_of::<Borrow>(), source, Self::validation_variable);
                let acyclic = count_acyclic(plan.graph, plan.work) == plan.ordinary;
                release_relation_plan(plan, release_value::<Borrow>);
                acyclic
            }
        }
    }

    pub(crate) unsafe extern "C" fn release_value<Borrow>(value: Slot) {
        unsafe { ptr::drop_in_place(value.cast::<Borrow>()) };
    }

    impl<Origin: Native, Epoch: CompiledEpoch> Encode for Op<Origin, Epoch> {
        fn encode(&self, writer: &mut Writer) { super::encode(self, writer); }
    }
    impl<Origin: Native, Epoch: CompiledEpoch> Decode for Op<Origin, Epoch> {
        fn decode(reader: &mut Reader<'_>) -> Result<Self> { super::decode(reader) }
    }

    impl<Origin: Native, Epoch: CompiledEpoch> Encode for Edge<Origin, Epoch> {
        fn encode(&self, writer: &mut Writer) { super::encode(self, writer); }
    }
    impl<Origin: Native, Epoch: CompiledEpoch> Decode for Edge<Origin, Epoch> {
        fn decode(reader: &mut Reader<'_>) -> Result<Self> { super::decode(reader) }
    }

    impl<Borrow: Native, Origin: Native, Epoch: CompiledEpoch> Encode for Node<Borrow, Origin, Epoch> {
        fn encode(&self, writer: &mut Writer) { super::encode(self, writer); }
    }
    impl<Borrow: Native, Origin: Native, Epoch: CompiledEpoch> Decode for Node<Borrow, Origin, Epoch> {
        fn decode(reader: &mut Reader<'_>) -> Result<Self> { super::decode(reader) }
    }

    impl<Borrow: Native, Origin: Native, Epoch: CompiledEpoch, Inputs: Default> Encode for Graph<Borrow, Origin, Epoch, Inputs> {
        fn encode(&self, writer: &mut Writer) { super::encode(self, writer); }
    }
    impl<Borrow: Native, Origin: Native, Epoch: CompiledEpoch, Inputs: Default> Decode for Graph<Borrow, Origin, Epoch, Inputs> {
        fn decode(reader: &mut Reader<'_>) -> Result<Self> { super::decode(reader) }
    }

    const _: () = {
        use crate::codec::ReadStatus;
        use crate::codec::contracts::{
            self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
        };
        #[repr(C)]
        struct Reader {
            identity: ReadCallback,
            position: ReadCallback,
            read: ReadCallback,
            element: ReadCallback,
            projection: ReadCallback,
            resources: ReadCallback,
            owners: ReadCallback,
            select: ReadCallback,
            initial: ReadCallback,
        }
        unsafe extern "C" fn build_identity<Origin: Native, Epoch: CompiledEpoch>(_context: Slot, destination: Slot) -> ReadStatus {
            unsafe {
                *destination.cast::<Op<Origin, Epoch>>() = Op::Identity;
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn build_position<Origin: Native, Epoch: CompiledEpoch>(context: Slot, destination: Slot) -> ReadStatus {
            let mut origin = <Origin as Native>::empty();
            #[repr(C)]
            struct Fields {
                origin: Slot,
            }
            #[repr(C)]
            struct Host {
                origin: ReadCallback,
            }
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_read_relation_op_position"]
                fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
            }
            let status = unsafe {
                payload(
                    context,
                    Fields {
                        origin: contracts::slot(&mut origin),
                    },
                    Host {
                        origin: contracts::read_value::<Origin>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            unsafe {
                *destination.cast::<Op<Origin, Epoch>>() = Op::Position(origin);
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn build_read<Origin: Native, Epoch: CompiledEpoch>(context: Slot, destination: Slot) -> ReadStatus {
            let mut word = <u32 as Native>::empty();
            let mut frame = <Option<usize> as Native>::empty();
            #[repr(C)]
            struct Fields {
                word: Slot,
                frame: Slot,
            }
            #[repr(C)]
            struct Host {
                word: ReadCallback,
                frame: ReadCallback,
            }
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_read_relation_op_read"]
                fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
            }
            let status = unsafe {
                payload(
                    context,
                    Fields {
                        word: contracts::slot(&mut word),
                        frame: contracts::slot(&mut frame),
                    },
                    Host {
                        word: contracts::read_value::<u32>,
                        frame: contracts::read_value::<Option<usize>>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            unsafe {
                *destination.cast::<Op<Origin, Epoch>>() = Op::Read {
                    word,
                    epoch: Epoch::input(),
                    frame,
                };
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn build_element<Origin: Native, Epoch: CompiledEpoch>(context: Slot, destination: Slot) -> ReadStatus {
            let mut fields = <Vec<usize> as Native>::empty();
            let mut index = <Option<Selector> as Native>::empty();
            #[repr(C)]
            struct Fields {
                fields: Slot,
                index: Slot,
            }
            #[repr(C)]
            struct Host {
                fields: ReadCallback,
                index: ReadCallback,
            }
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_read_relation_op_element"]
                fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
            }
            let status = unsafe {
                payload(
                    context,
                    Fields {
                        fields: contracts::slot(&mut fields),
                        index: contracts::slot(&mut index),
                    },
                    Host {
                        fields: contracts::read_value::<Vec<usize>>,
                        index: contracts::read_value::<Option<Selector>>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            unsafe {
                *destination.cast::<Op<Origin, Epoch>>() = Op::Element { fields, index };
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn build_projection<Origin: Native, Epoch: CompiledEpoch>(context: Slot, destination: Slot) -> ReadStatus {
            let mut fields = <Vec<usize> as Native>::empty();
            #[repr(C)]
            struct Fields {
                fields: Slot,
            }
            #[repr(C)]
            struct Host {
                fields: ReadCallback,
            }
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_read_relation_op_projection"]
                fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
            }
            let status = unsafe {
                payload(
                    context,
                    Fields {
                        fields: contracts::slot(&mut fields),
                    },
                    Host {
                        fields: contracts::read_value::<Vec<usize>>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            unsafe {
                *destination.cast::<Op<Origin, Epoch>>() = Op::Projection(fields);
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn build_resources<Origin: Native, Epoch: CompiledEpoch>(_context: Slot, destination: Slot) -> ReadStatus {
            unsafe {
                *destination.cast::<Op<Origin, Epoch>>() = Op::Resources;
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn build_owners<Origin: Native, Epoch: CompiledEpoch>(_context: Slot, destination: Slot) -> ReadStatus {
            unsafe {
                *destination.cast::<Op<Origin, Epoch>>() = Op::Owners;
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn build_select<Origin: Native, Epoch: CompiledEpoch>(context: Slot, destination: Slot) -> ReadStatus {
            let mut indices = <Vec<Option<Selector>> as Native>::empty();
            #[repr(C)]
            struct Fields {
                indices: Slot,
            }
            #[repr(C)]
            struct Host {
                indices: ReadCallback,
            }
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_read_relation_op_select"]
                fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
            }
            let status = unsafe {
                payload(
                    context,
                    Fields {
                        indices: contracts::slot(&mut indices),
                    },
                    Host {
                        indices: contracts::read_value::<Vec<Option<Selector>>>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            unsafe {
                *destination.cast::<Op<Origin, Epoch>>() = Op::Select(indices);
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn build_initial<Origin: Native, Epoch: CompiledEpoch>(context: Slot, destination: Slot) -> ReadStatus {
            let mut origin = <Origin as Native>::empty();
            let mut frame = <Option<usize> as Native>::empty();
            #[repr(C)]
            struct Fields {
                origin: Slot,
                frame: Slot,
            }
            #[repr(C)]
            struct Host {
                origin: ReadCallback,
                frame: ReadCallback,
            }
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_read_relation_op_initial"]
                fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
            }
            let status = unsafe {
                payload(
                    context,
                    Fields {
                        origin: contracts::slot(&mut origin),
                        frame: contracts::slot(&mut frame),
                    },
                    Host {
                        origin: contracts::read_value::<Origin>,
                        frame: contracts::read_value::<Option<usize>>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            unsafe {
                *destination.cast::<Op<Origin, Epoch>>() = Op::Initial { origin, frame };
            }
            ReadStatus::Success
        }
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_read_relation_op"]
            fn read(
                input: contracts::Bytes,
                position: *mut usize,
                context: Slot,
                output: Slot,
                host: Reader,
            ) -> ReadStatus;
        }
        impl<Origin: Native, Epoch: CompiledEpoch> Native for Op<Origin, Epoch> {
            fn empty() -> Self {
                Self::Identity
            }
            unsafe fn write(&self, destination: Slot) {
                match self {
                    Self::Identity => {
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_relation_op_identity"]
                            fn write(
                                output: Slot,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe { write(destination, contracts::append) }
                    }
                    Self::Position(origin) => {
                        #[repr(C)]
                        struct Fields {
                            origin: Slot,
                        }
                        #[repr(C)]
                        struct Host {
                            origin: WriteCallback,
                        }
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_relation_op_position"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Host,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                destination,
                                Fields {
                                    origin: contracts::address(origin).cast_mut(),
                                },
                                Host {
                                    origin: contracts::write_value::<Origin>,
                                },
                                contracts::append,
                            )
                        }
                    }
                    Self::Read { word, frame, .. } => {
                        #[repr(C)]
                        struct Fields {
                            word: Slot,
                            frame: Slot,
                        }
                        #[repr(C)]
                        struct Host {
                            word: WriteCallback,
                            frame: WriteCallback,
                        }
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_relation_op_read"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Host,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                destination,
                                Fields {
                                    word: contracts::address(word).cast_mut(),
                                    frame: contracts::address(frame).cast_mut(),
                                },
                                Host {
                                    word: contracts::write_value::<u32>,
                                    frame: contracts::write_value::<Option<usize>>,
                                },
                                contracts::append,
                            )
                        }
                    }
                    Self::Element { fields, index } => {
                        #[repr(C)]
                        struct Fields {
                            fields: Slot,
                            index: Slot,
                        }
                        #[repr(C)]
                        struct Host {
                            fields: WriteCallback,
                            index: WriteCallback,
                        }
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_relation_op_element"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Host,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                destination,
                                Fields {
                                    fields: contracts::address(fields).cast_mut(),
                                    index: contracts::address(index).cast_mut(),
                                },
                                Host {
                                    fields: contracts::write_value::<Vec<usize>>,
                                    index: contracts::write_value::<Option<Selector>>,
                                },
                                contracts::append,
                            )
                        }
                    }
                    Self::Projection(fields) => {
                        #[repr(C)]
                        struct Fields {
                            fields: Slot,
                        }
                        #[repr(C)]
                        struct Host {
                            fields: WriteCallback,
                        }
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_relation_op_projection"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Host,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                destination,
                                Fields {
                                    fields: contracts::address(fields).cast_mut(),
                                },
                                Host {
                                    fields: contracts::write_value::<Vec<usize>>,
                                },
                                contracts::append,
                            )
                        }
                    }
                    Self::Resources => {
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_relation_op_resources"]
                            fn write(
                                output: Slot,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe { write(destination, contracts::append) }
                    }
                    Self::Owners => {
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_relation_op_owners"]
                            fn write(
                                output: Slot,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe { write(destination, contracts::append) }
                    }
                    Self::Select(indices) => {
                        #[repr(C)]
                        struct Fields {
                            indices: Slot,
                        }
                        #[repr(C)]
                        struct Host {
                            indices: WriteCallback,
                        }
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_relation_op_select"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Host,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                destination,
                                Fields {
                                    indices: contracts::address(indices).cast_mut(),
                                },
                                Host {
                                    indices: contracts::write_value::<Vec<Option<Selector>>>,
                                },
                                contracts::append,
                            )
                        }
                    }
                    Self::Initial { origin, frame } => {
                        #[repr(C)]
                        struct Fields {
                            origin: Slot,
                            frame: Slot,
                        }
                        #[repr(C)]
                        struct Host {
                            origin: WriteCallback,
                            frame: WriteCallback,
                        }
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_relation_op_initial"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Host,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                destination,
                                Fields {
                                    origin: contracts::address(origin).cast_mut(),
                                    frame: contracts::address(frame).cast_mut(),
                                },
                                Host {
                                    origin: contracts::write_value::<Origin>,
                                    frame: contracts::write_value::<Option<usize>>,
                                },
                                contracts::append,
                            )
                        }
                    }
                }
            }
            unsafe fn read(context: Slot, destination: &mut Self) -> ReadStatus {
                let (bytes, position) = unsafe { contracts::input(context) };
                unsafe {
                    read(
                        bytes,
                        position,
                        context,
                        contracts::slot(destination),
                        Reader {
                            identity: build_identity::<Origin, Epoch>,
                            position: build_position::<Origin, Epoch>,
                            read: build_read::<Origin, Epoch>,
                            element: build_element::<Origin, Epoch>,
                            projection: build_projection::<Origin, Epoch>,
                            resources: build_resources::<Origin, Epoch>,
                            owners: build_owners::<Origin, Epoch>,
                            select: build_select::<Origin, Epoch>,
                            initial: build_initial::<Origin, Epoch>,
                        },
                    )
                }
            }
        }
    };

    const _: () = {
        use crate::codec::ReadStatus;
        use crate::codec::contracts::{
            self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
        };
        #[repr(C)]
        struct Fields {
            from: Slot,
            op: Slot,
            when: Slot,
        }
        #[repr(C)]
        struct Writer {
            from: WriteCallback,
            op: WriteCallback,
            when: WriteCallback,
        }
        #[repr(C)]
        struct Reader {
            from: ReadCallback,
            op: ReadCallback,
            when: ReadCallback,
        }
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_write_relation_edge"]
            fn write(output: Slot, fields: Fields, host: Writer);
            #[link_name = "bootstrap.contract_codec::contract_read_relation_edge"]
            fn read(context: Slot, fields: Fields, host: Reader) -> ReadStatus;
        }
        impl<Origin: Native, Epoch: CompiledEpoch> Native for Edge<Origin, Epoch> {
            fn empty() -> Self {
                Self {
                    from: <usize as Native>::empty(),
                    op: <Op<Origin, Epoch> as Native>::empty(),
                    when: RelationPath::Cases(<Condition as Native>::empty()),
                }
            }
            unsafe fn write(&self, output: Slot) {
                let when = self.when.condition();
                unsafe {
                    write(
                        output,
                        Fields {
                            from: contracts::address(&self.from).cast_mut(),
                            op: contracts::address(&self.op).cast_mut(),
                            when: contracts::address(when.as_ref()).cast_mut(),
                        },
                        Writer {
                            from: contracts::write_value::<usize>,
                            op: contracts::write_value::<Op<Origin, Epoch>>,
                            when: contracts::write_value::<Condition>,
                        },
                    )
                }
            }
            unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                let mut when = <Condition as Native>::empty();
                let status = unsafe {
                    read(
                        context,
                        Fields {
                            from: contracts::slot(&mut output.from),
                            op: contracts::slot(&mut output.op),
                            when: contracts::slot(&mut when),
                        },
                        Reader {
                            from: contracts::read_value::<usize>,
                            op: contracts::read_value::<Op<Origin, Epoch>>,
                            when: contracts::read_value::<Condition>,
                        },
                    )
                };
                if status != ReadStatus::Success {
                    return status;
                }
                output.when = RelationPath::Cases(when);
                ReadStatus::Success
            }
        }
    };

    const _: () = {
        use crate::codec::ReadStatus;
        use crate::codec::contracts::{
            self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
        };
        #[repr(C)]
        struct Fields {
            seeds: Slot,
            edges: Slot,
        }
        #[repr(C)]
        struct Writer {
            seeds: WriteCallback,
            edges: WriteCallback,
        }
        #[repr(C)]
        struct Reader {
            seeds: ReadCallback,
            edges: ReadCallback,
        }
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_write_relation_node"]
            fn write(output: Slot, fields: Fields, host: Writer);
            #[link_name = "bootstrap.contract_codec::contract_read_relation_node"]
            fn read(context: Slot, fields: Fields, host: Reader) -> ReadStatus;
        }
        impl<Borrow: Native, Origin: Native, Epoch: CompiledEpoch> Native for Node<Borrow, Origin, Epoch> {
            fn empty() -> Self {
                Self {
                    seeds: <Borrow as Native>::empty(),
                    edges: <Vec<Edge<Origin, Epoch>> as Native>::empty(),
                }
            }
            unsafe fn write(&self, output: Slot) {
                unsafe {
                    write(
                        output,
                        Fields {
                            seeds: contracts::address(&self.seeds).cast_mut(),
                            edges: contracts::address(&self.edges).cast_mut(),
                        },
                        Writer {
                            seeds: contracts::write_value::<Borrow>,
                            edges: contracts::write_value::<Vec<Edge<Origin, Epoch>>>,
                        },
                    )
                }
            }
            unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                let status = unsafe {
                    read(
                        context,
                        Fields {
                            seeds: contracts::slot(&mut output.seeds),
                            edges: contracts::slot(&mut output.edges),
                        },
                        Reader {
                            seeds: contracts::read_value::<Borrow>,
                            edges: contracts::read_value::<Vec<Edge<Origin, Epoch>>>,
                        },
                    )
                };
                if status != ReadStatus::Success {
                    return status;
                }
                ReadStatus::Success
            }
        }
    };

    crate::codec::contracts::codec!(Write);

    const _: () = {
        use crate::codec::ReadStatus;
        use crate::codec::contracts::{
            self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
        };
        #[repr(C)]
        struct Fields {
            target: Slot,
            fields: Slot,
            when: Slot,
        }
        #[repr(C)]
        struct Writer {
            target: WriteCallback,
            fields: WriteCallback,
            when: WriteCallback,
        }
        #[repr(C)]
        struct Reader {
            target: ReadCallback,
            fields: ReadCallback,
            when: ReadCallback,
        }
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_write_relation_write"]
            fn write(output: Slot, fields: Fields, host: Writer);
            #[link_name = "bootstrap.contract_codec::contract_read_relation_write"]
            fn read(context: Slot, fields: Fields, host: Reader) -> ReadStatus;
        }
        impl Native for Write {
            fn empty() -> Self {
                Self {
                    target: <usize as Native>::empty(),
                    fields: <Option<Vec<(u32, usize)>> as Native>::empty(),
                    when: <Condition as Native>::empty(),
                }
            }
            unsafe fn write(&self, output: Slot) {
                unsafe {
                    write(
                        output,
                        Fields {
                            target: contracts::address(&self.target).cast_mut(),
                            fields: contracts::address(&self.fields).cast_mut(),
                            when: contracts::address(&self.when).cast_mut(),
                        },
                        Writer {
                            target: contracts::write_value::<usize>,
                            fields: contracts::write_value::<Option<Vec<(u32, usize)>>>,
                            when: contracts::write_value::<Condition>,
                        },
                    )
                }
            }
            unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                let status = unsafe {
                    read(
                        context,
                        Fields {
                            target: contracts::slot(&mut output.target),
                            fields: contracts::slot(&mut output.fields),
                            when: contracts::slot(&mut output.when),
                        },
                        Reader {
                            target: contracts::read_value::<usize>,
                            fields: contracts::read_value::<Option<Vec<(u32, usize)>>>,
                            when: contracts::read_value::<Condition>,
                        },
                    )
                };
                if status != ReadStatus::Success {
                    return status;
                }
                ReadStatus::Success
            }
        }
    };

    crate::codec::contracts::codec!(Frame);

    const _: () = {
        use crate::codec::ReadStatus;
        use crate::codec::contracts::{
            self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
        };
        #[repr(C)]
        struct Fields {
            parent: Slot,
            writes: Slot,
        }
        #[repr(C)]
        struct Writer {
            parent: WriteCallback,
            writes: WriteCallback,
        }
        #[repr(C)]
        struct Reader {
            parent: ReadCallback,
            writes: ReadCallback,
        }
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_write_relation_frame"]
            fn write(output: Slot, fields: Fields, host: Writer);
            #[link_name = "bootstrap.contract_codec::contract_read_relation_frame"]
            fn read(context: Slot, fields: Fields, host: Reader) -> ReadStatus;
        }
        impl Native for Frame {
            fn empty() -> Self {
                Self {
                    parent: <Option<usize> as Native>::empty(),
                    writes: <Vec<Write> as Native>::empty(),
                }
            }
            unsafe fn write(&self, output: Slot) {
                unsafe {
                    write(
                        output,
                        Fields {
                            parent: contracts::address(&self.parent).cast_mut(),
                            writes: contracts::address(&self.writes).cast_mut(),
                        },
                        Writer {
                            parent: contracts::write_value::<Option<usize>>,
                            writes: contracts::write_value::<Vec<Write>>,
                        },
                    )
                }
            }
            unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                let status = unsafe {
                    read(
                        context,
                        Fields {
                            parent: contracts::slot(&mut output.parent),
                            writes: contracts::slot(&mut output.writes),
                        },
                        Reader {
                            parent: contracts::read_value::<Option<usize>>,
                            writes: contracts::read_value::<Vec<Write>>,
                        },
                    )
                };
                if status != ReadStatus::Success {
                    return status;
                }
                ReadStatus::Success
            }
        }
    };

    const _: () = {
        use crate::codec::ReadStatus;
        use crate::codec::contracts::{
            self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
        };
        #[repr(C)]
        struct Fields {
            nodes: Slot,
            variables: Slot,
            frames: Slot,
        }
        #[repr(C)]
        struct Writer {
            nodes: WriteCallback,
            variables: WriteCallback,
            frames: WriteCallback,
        }
        #[repr(C)]
        struct Reader {
            nodes: ReadCallback,
            variables: ReadCallback,
            frames: ReadCallback,
        }
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_write_relation_graph"]
            fn write(output: Slot, fields: Fields, host: Writer);
            #[link_name = "bootstrap.contract_codec::contract_read_relation_graph"]
            fn read(context: Slot, fields: Fields, host: Reader) -> ReadStatus;
        }
        impl<Borrow: Native, Origin: Native, Epoch: CompiledEpoch, Inputs: Default> Native for Graph<Borrow, Origin, Epoch, Inputs> {
            fn empty() -> Self {
                Self {
                    nodes: <Vec<Node<Borrow, Origin, Epoch>> as Native>::empty(),
                    variables: <BTreeSet<usize> as Native>::empty(),
                    frames: <Vec<Frame> as Native>::empty(),
                    inputs: Inputs::default(),
                }
            }
            unsafe fn write(&self, output: Slot) {
                unsafe {
                    write(
                        output,
                        Fields {
                            nodes: contracts::address(&self.nodes).cast_mut(),
                            variables: contracts::address(&self.variables).cast_mut(),
                            frames: contracts::address(&self.frames).cast_mut(),
                        },
                        Writer {
                            nodes: contracts::write_value::<Vec<Node<Borrow, Origin, Epoch>>>,
                            variables: contracts::write_value::<BTreeSet<usize>>,
                            frames: contracts::write_value::<Vec<Frame>>,
                        },
                    )
                }
            }
            unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                let status = unsafe {
                    read(
                        context,
                        Fields {
                            nodes: contracts::slot(&mut output.nodes),
                            variables: contracts::slot(&mut output.variables),
                            frames: contracts::slot(&mut output.frames),
                        },
                        Reader {
                            nodes: contracts::read_value::<Vec<Node<Borrow, Origin, Epoch>>>,
                            variables: contracts::read_value::<BTreeSet<usize>>,
                            frames: contracts::read_value::<Vec<Frame>>,
                        },
                    )
                };
                if status != ReadStatus::Success {
                    return status;
                }
                if !output.valid_indices() {
                    return unsafe { contracts::fail(context, "invalid bound read relation") };
                }
                if !output.acyclic() {
                    return unsafe {
                        contracts::fail(context, "cyclic read expression without an input binding")
                    };
                }
                ReadStatus::Success
            }
        }
    };

}

#[cfg(feature = "linker")]
pub(crate) mod initialization {
    use super::*;

    #[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
    pub(crate) enum Source<Origin, Borrow> {
        Position(Origin),
        Task(Borrow),
    }

    /// A normal-return guarantee names actual initialized locations.
    #[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
    pub(crate) struct Fact<Origin, Borrow, Condition> {
        pub source: Source<Origin, Borrow>,
        pub when: Condition,
    }

    #[derive(Clone, Copy)]
    #[repr(u32)]
    enum SourceKind { Position, Task }

    #[repr(C)]
    struct SourceReader {
        position: Read,
        task: Read,
    }

    #[repr(C)]
    struct Fields {
        source: Slot,
        when: Slot,
    }

    #[repr(C)]
    struct Writer {
        source: Write,
        when: Write,
    }

    #[repr(C)]
    struct Reader {
        source: Read,
        when: Read,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.contract_codec::contract_write_initialization_source"]
        fn write_source(
            output: Slot, kind: SourceKind, value: Address, write: Write,
            append: unsafe extern "C" fn(Slot, *const u8, usize),
        );
        #[link_name = "bootstrap.contract_codec::contract_read_initialization_source"]
        fn read_source(
            input: Bytes, position: *mut usize, context: Slot, output: Slot, host: SourceReader,
        ) -> ReadStatus;
        #[link_name = "bootstrap.contract_codec::contract_write_initialization"]
        fn write_fact(output: Slot, fields: Fields, host: Writer);
        #[link_name = "bootstrap.contract_codec::contract_read_initialization"]
        fn read_fact(context: Slot, fields: Fields, host: Reader) -> ReadStatus;
    }

    unsafe extern "C" fn read_position<Origin: Native, Borrow>(
        context: Slot, destination: Slot,
    ) -> ReadStatus {
        let mut origin = Origin::empty();
        let status = unsafe { Origin::read(context, &mut origin) };
        if status == ReadStatus::Success {
            unsafe { *destination.cast::<Source<Origin, Borrow>>() = Source::Position(origin) };
        }
        status
    }

    unsafe extern "C" fn read_task<Origin, Borrow: Native>(
        context: Slot, destination: Slot,
    ) -> ReadStatus {
        let mut borrow = Borrow::empty();
        let status = unsafe { Borrow::read(context, &mut borrow) };
        if status == ReadStatus::Success {
            unsafe { *destination.cast::<Source<Origin, Borrow>>() = Source::Task(borrow) };
        }
        status
    }

    impl<Origin: Native, Borrow: Native> Native for Source<Origin, Borrow> {
        fn empty() -> Self { Self::Task(Borrow::empty()) }

        unsafe fn write(&self, destination: Slot) {
            let (kind, value, write): (_, _, Write) = match self {
                Self::Position(origin) => (SourceKind::Position, address(origin), write_value::<Origin>),
                Self::Task(borrow) => (SourceKind::Task, address(borrow), write_value::<Borrow>),
            };
            unsafe { write_source(destination, kind, value, write, append) };
        }

        unsafe fn read(context: Slot, destination: &mut Self) -> ReadStatus {
            let (bytes, position) = unsafe { input(context) };
            unsafe {
                read_source(bytes, position, context, slot(destination), SourceReader {
                    position: read_position::<Origin, Borrow>,
                    task: read_task::<Origin, Borrow>,
                })
            }
        }
    }

    impl<Origin: Native, Borrow: Native, Condition: Native> Native for Fact<Origin, Borrow, Condition> {
        fn empty() -> Self { Self { source: Source::empty(), when: Condition::empty() } }

        unsafe fn write(&self, output: Slot) {
            let fields = Fields { source: address(&self.source).cast_mut(), when: address(&self.when).cast_mut() };
            let host = Writer { source: write_value::<Source<Origin, Borrow>>, when: write_value::<Condition> };
            unsafe { write_fact(output, fields, host) };
        }

        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            let fields = Fields { source: slot(&mut output.source), when: slot(&mut output.when) };
            let host = Reader { source: read_value::<Source<Origin, Borrow>>, when: read_value::<Condition> };
            unsafe { read_fact(context, fields, host) }
        }
    }
}

#[cfg(feature = "linker")]
pub(crate) mod domain {
    use super::element_proofs::ElementProofs;
    use crate::{ast::Target, ir::*};

    #[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
    pub(crate) struct Output {
        pub binding: usize,
        pub domain: Option<usize>,
        pub words: Vec<u32>,
    }
    #[derive(Clone)]
    pub(crate) struct Interface<Proof> {
        pub instance: String,
        pub target: Target,
        pub buffers: Vec<Buffer>,
        pub textures: Vec<TextureBinding>,
        pub write_regions: std::collections::BTreeMap<usize, std::collections::BTreeSet<(u32, u32)>>,
        pub uniforms: Vec<Uniform>,
        pub length_requirements: Vec<(usize, usize)>,
        pub element_requirements: Vec<ElementFact>,
        pub prefix_guarantees: Vec<PrefixRelation>,
        pub outputs: Vec<Output>,
        pub elements: ElementProofs<Proof>,
    }

    crate::codec::contracts::projected_record!(Output,
        "bootstrap.contract_codec::contract_write_domain_output", "bootstrap.contract_codec::contract_read_domain_output", {
            binding: usize,
            domain: Option<usize>,
            words: Vec<u32>,
        });

    crate::codec::contracts::projected_record!(@ [Proof], Interface<Proof>,
        "bootstrap.contract_codec::contract_write_domain_interface", "bootstrap.contract_codec::contract_read_domain_interface", {
            instance: String,
            target: Target,
            buffers: Vec<Buffer>,
            textures: Vec<TextureBinding>,
            write_regions: std::collections::BTreeMap<usize, std::collections::BTreeSet<(u32, u32)>>,
            uniforms: Vec<Uniform>,
            length_requirements: Vec<(usize, usize)>,
            element_requirements: Vec<ElementFact>,
            prefix_guarantees: Vec<PrefixRelation>,
            outputs: Vec<Output>,
            elements: ElementProofs<Proof>,
        }, {});
}


#[cfg(feature = "linker")]
#[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) enum TaskProjection {
    Returned(usize, Option<crate::compiled_facts::ValueIdentity>),
    Writes,
    Places,
    Initialized(Vec<Option<crate::compiled_facts::ValueIdentity>>),
}

#[cfg(feature = "linker")]
crate::codec::contracts::codec!(TaskProjection);

#[cfg(feature = "linker")]
const _: () = {
    use crate::compiled_facts::ValueIdentity;
    use crate::codec::ReadStatus;
    use crate::codec::contracts::{
        self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
    };
    #[repr(C)]
    struct Reader {
        returned: ReadCallback,
        writes: ReadCallback,
        places: ReadCallback,
        initialized: ReadCallback,
    }
    unsafe extern "C" fn build_returned(context: Slot, destination: Slot) -> ReadStatus {
        let mut component = <usize as Native>::empty();
        let mut source = <Option<ValueIdentity> as Native>::empty();
        #[repr(C)]
        struct Fields {
            component: Slot,
            source: Slot,
        }
        #[repr(C)]
        struct Host {
            component: ReadCallback,
            source: ReadCallback,
        }
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_read_task_projection_returned"]
            fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
        }
        let status = unsafe {
            payload(
                context,
                Fields {
                    component: contracts::slot(&mut component),
                    source: contracts::slot(&mut source),
                },
                Host {
                    component: contracts::read_value::<usize>,
                    source: contracts::read_value::<Option<ValueIdentity>>,
                },
            )
        };
        if status != ReadStatus::Success {
            return status;
        }
        unsafe {
            *destination.cast::<TaskProjection>() = TaskProjection::Returned(component, source);
        }
        ReadStatus::Success
    }
    unsafe extern "C" fn build_writes(_context: Slot, destination: Slot) -> ReadStatus {
        unsafe {
            *destination.cast::<TaskProjection>() = TaskProjection::Writes;
        }
        ReadStatus::Success
    }
    unsafe extern "C" fn build_places(_context: Slot, destination: Slot) -> ReadStatus {
        unsafe {
            *destination.cast::<TaskProjection>() = TaskProjection::Places;
        }
        ReadStatus::Success
    }
    unsafe extern "C" fn build_initialized(context: Slot, destination: Slot) -> ReadStatus {
        let mut returned = <Vec<Option<ValueIdentity>> as Native>::empty();
        #[repr(C)]
        struct Fields {
            returned: Slot,
        }
        #[repr(C)]
        struct Host {
            returned: ReadCallback,
        }
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_read_task_projection_initialized"]
            fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
        }
        let status = unsafe {
            payload(
                context,
                Fields {
                    returned: contracts::slot(&mut returned),
                },
                Host {
                    returned: contracts::read_value::<Vec<Option<ValueIdentity>>>,
                },
            )
        };
        if status != ReadStatus::Success {
            return status;
        }
        unsafe {
            *destination.cast::<TaskProjection>() = TaskProjection::Initialized(returned);
        }
        ReadStatus::Success
    }
    unsafe extern "C" {
        #[link_name = "bootstrap.contract_codec::contract_read_task_projection"]
        fn read(
            input: contracts::Bytes,
            position: *mut usize,
            context: Slot,
            output: Slot,
            host: Reader,
        ) -> ReadStatus;
    }
    impl Native for TaskProjection {
        fn empty() -> Self {
            Self::Writes
        }
        unsafe fn write(&self, destination: Slot) {
            match self {
                Self::Returned(component, source) => {
                    #[repr(C)]
                    struct Fields {
                        component: Slot,
                        source: Slot,
                    }
                    #[repr(C)]
                    struct Host {
                        component: WriteCallback,
                        source: WriteCallback,
                    }
                    unsafe extern "C" {
                        #[link_name = "bootstrap.contract_codec::contract_write_task_projection_returned"]
                        fn write(
                            output: Slot,
                            fields: Fields,
                            host: Host,
                            append: unsafe extern "C" fn(Slot, *const u8, usize),
                        );
                    }
                    unsafe {
                        write(
                            destination,
                            Fields {
                                component: contracts::address(component).cast_mut(),
                                source: contracts::address(source).cast_mut(),
                            },
                            Host {
                                component: contracts::write_value::<usize>,
                                source: contracts::write_value::<Option<ValueIdentity>>,
                            },
                            contracts::append,
                        )
                    }
                }
                Self::Writes => {
                    unsafe extern "C" {
                        #[link_name = "bootstrap.contract_codec::contract_write_task_projection_writes"]
                        fn write(
                            output: Slot,
                            append: unsafe extern "C" fn(Slot, *const u8, usize),
                        );
                    }
                    unsafe { write(destination, contracts::append) }
                }
                Self::Places => {
                    unsafe extern "C" {
                        #[link_name = "bootstrap.contract_codec::contract_write_task_projection_places"]
                        fn write(
                            output: Slot,
                            append: unsafe extern "C" fn(Slot, *const u8, usize),
                        );
                    }
                    unsafe { write(destination, contracts::append) }
                }
                Self::Initialized(returned) => {
                    #[repr(C)]
                    struct Fields {
                        returned: Slot,
                    }
                    #[repr(C)]
                    struct Host {
                        returned: WriteCallback,
                    }
                    unsafe extern "C" {
                        #[link_name = "bootstrap.contract_codec::contract_write_task_projection_initialized"]
                        fn write(
                            output: Slot,
                            fields: Fields,
                            host: Host,
                            append: unsafe extern "C" fn(Slot, *const u8, usize),
                        );
                    }
                    unsafe {
                        write(
                            destination,
                            Fields {
                                returned: contracts::address(returned).cast_mut(),
                            },
                            Host {
                                returned: contracts::write_value::<Vec<Option<ValueIdentity>>>,
                            },
                            contracts::append,
                        )
                    }
                }
            }
        }
        unsafe fn read(context: Slot, destination: &mut Self) -> ReadStatus {
            let (bytes, position) = unsafe { contracts::input(context) };
            unsafe {
                read(
                    bytes,
                    position,
                    context,
                    contracts::slot(destination),
                    Reader {
                        returned: build_returned,
                        writes: build_writes,
                        places: build_places,
                        initialized: build_initialized,
                    },
                )
            }
        }
    }
};

#[cfg(feature = "linker")]
/// Resource paths encoded in compiled objects, shared by the producer and its linker consumer.
pub(crate) mod resources {
    use super::{self as contracts, Address, Native, Read as ReadCallback, Slot, Write as WriteCallback};
    use crate::{ast::Target, codec::ReadStatus, compiled_facts::{Selector, conditions::Condition}};
    use std::collections::{BTreeMap, BTreeSet};

    #[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
    pub(crate) enum Part {
        Field(usize),
        Elements,
        Selected(Option<Selector>),
    }

    #[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
    pub(crate) struct Input {
        pub parameter: usize,
        pub fields: Vec<Part>,
    }

    #[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
    pub(crate) enum OutputKind {
        Returned,
        Written(usize),
    }

    pub(crate) type TargetRequirements = BTreeMap<Target, BTreeSet<Condition>>;
    pub(crate) type Requirements = BTreeMap<Input, TargetRequirements>;

    pub(crate) mod residency {
        use super::super::NormalizeContract;
        use crate::compiled_facts::contract::Normalizer;

        type Context = Slot;

        impl<Proof: Clone + Encode + NormalizeContract> NormalizeContract for Contract<Proof> {
            fn normalize_contract(&mut self, normal: &mut Normalizer) {
                for conditions in self.required.values_mut().flat_map(BTreeMap::values_mut) {
                    let mut result=normal.condition(&Condition::constant(false));
                    for condition in std::mem::take(conditions){result=normal.union(&result,&condition);}
                    conditions.insert(result);
                }
                unsafe {
                    normalize_residency_calls(
                        ptr::from_mut(normal).cast(), self.calls.as_mut_ptr().cast(), self.calls.len(),
                        ResidencyCallLayout::for_proof::<Proof>(), normalize_residency_clause, residency_normalization::<Proof>(),
                    );
                }
            }
        }

        impl<Proof: Clone + Encode + NormalizeContract> NormalizeContract for Residency<Output<Proof>> {
            fn normalize_contract(&mut self, normal: &mut Normalizer) {
                unsafe {
                    normalize_residency_value(ptr::from_mut(normal).cast(), ptr::from_mut(self).cast(),
                        residency_normalization::<Proof>());
                }
            }
        }

        #[derive(Default)]
        #[repr(C)]
        struct ResidencyNormalization {
            condition: Context,
            yes: Context,
            no: Context,
            origins: Context,
        }

        #[derive(Default)]
        #[repr(C)]
        struct ResidencyNormalizationModel { arguments: Context, bindings: Context }

        #[repr(C)]
        struct ResidencyNormalizationOrigin { model: ResidencyNormalizationModel, present: u32 }

        #[repr(C)]
        struct ResidencyCallLayout {
            stride: usize,
            arguments: usize,
            bindings: usize,
            path: usize,
        }

        impl ResidencyCallLayout {
            const fn for_proof<Proof>() -> Self {
                Self {
                    stride: size_of::<Call<Proof>>(),
                    arguments: std::mem::offset_of!(Call<Proof>, arguments),
                    bindings: std::mem::offset_of!(Call<Proof>, bindings),
                    path: std::mem::offset_of!(Call<Proof>, path),
                }
            }
        }

        #[repr(C)]
        struct ResidencyNormalizationHost {
            project: unsafe extern "C" fn(Context) -> ResidencyNormalization,
            condition: unsafe extern "C" fn(Context, Context),
            origins: unsafe extern "C" fn(Context, Context),
            arguments: unsafe extern "C" fn(Context, Context),
            bindings: unsafe extern "C" fn(Context, Context),
        }

        unsafe extern "C" {
            #[link_name = "bootstrap.native_model::normalize_residency_value"]
            fn normalize_residency_value(normal: Context, residency: Context, host: ResidencyNormalizationHost);
            #[link_name = "bootstrap.native_model::normalize_residency_arguments"]
            fn normalize_residency_arguments(normal: Context, cursor: Context,
                next: unsafe extern "C" fn(Context) -> Context, host: ResidencyNormalizationHost);
            #[link_name = "bootstrap.native_model::normalize_residency_origins"]
            fn normalize_residency_origins(normal: Context, cursor: Context,
                next: unsafe extern "C" fn(Context) -> ResidencyNormalizationOrigin,
                publish: unsafe extern "C" fn(Context), host: ResidencyNormalizationHost);
            #[link_name = "bootstrap.native_model::normalize_residency_calls"]
            fn normalize_residency_calls(normal: Context, calls: Context, count: usize, layout: ResidencyCallLayout,
                clause: unsafe extern "C" fn(Context, Context), host: ResidencyNormalizationHost);
        }

        fn residency_normalization<Proof: Clone + Encode + NormalizeContract>() -> ResidencyNormalizationHost {
            ResidencyNormalizationHost {
                project: project_residency_normalization::<Proof>,
                condition: normalize_residency_condition,
                origins: normalize_residency_origin_set::<Proof>,
                arguments: normalize_residency_argument_map::<Proof>,
                bindings: normalize_residency_binding_map::<Proof>,
            }
        }

        unsafe extern "C" fn project_residency_normalization<Proof>(residency: Context) -> ResidencyNormalization {
            match unsafe { &mut *residency.cast::<Residency<Output<Proof>>>() } {
                Residency::Absent => ResidencyNormalization::default(),
                Residency::Selected(condition, yes, no) => ResidencyNormalization {
                    condition: ptr::from_mut(condition.as_mut()).cast(),
                    yes: ptr::from_mut(yes.as_mut()).cast(),
                    no: ptr::from_mut(no.as_mut()).cast(),
                    origins: ptr::null_mut(),
                },
                Residency::Origins(origins) => ResidencyNormalization {
                    origins: ptr::from_mut(origins).cast(),
                    ..Default::default()
                },
            }
        }

        unsafe extern "C" fn normalize_residency_condition(normal: Context, condition: Context) {
            let normal = unsafe { &mut *normal.cast::<Normalizer>() };
            let condition = unsafe { &mut *condition.cast::<Condition>() };
            *condition = normal.condition(condition);
        }

        struct OriginNormalization<'a, Proof> {
            input: std::collections::btree_set::IntoIter<Origin<Output<Proof>>>,
            output: &'a mut BTreeSet<Origin<Output<Proof>>>,
            current: Option<Origin<Output<Proof>>>,
        }

        impl<Proof: Encode> OriginNormalization<'_, Proof> {
            unsafe extern "C" fn next(cursor: Context) -> ResidencyNormalizationOrigin {
                let state = unsafe { &mut *cursor.cast::<Self>() };
                let Some(origin) = state.input.next() else {
                    return ResidencyNormalizationOrigin { model: Default::default(), present: 0 };
                };
                let model = match state.current.insert(origin) {
                    Origin::Output(output) => ResidencyNormalizationModel {
                        arguments: ptr::from_mut(&mut output.arguments).cast(),
                        bindings: ptr::from_mut(&mut output.bindings).cast(),
                    },
                    _ => ResidencyNormalizationModel::default(),
                };
                ResidencyNormalizationOrigin { model, present: 1 }
            }

            unsafe extern "C" fn publish(cursor: Context) {
                let state = unsafe { &mut *cursor.cast::<Self>() };
                // B publishes each returned item after changing its ordered key.
                state.output.insert(state.current.take().unwrap());
            }
        }

        unsafe extern "C" fn normalize_residency_origin_set<Proof: Clone + Encode + NormalizeContract>(normal: Context, origins: Context) {
            let output = unsafe { &mut *origins.cast::<BTreeSet<Origin<Output<Proof>>>>() };
            let mut state = OriginNormalization { input: std::mem::take(output).into_iter(), output, current: None };
            unsafe {
                normalize_residency_origins(normal, ptr::from_mut(&mut state).cast(),
                    OriginNormalization::<Proof>::next, OriginNormalization::<Proof>::publish, residency_normalization::<Proof>());
            }
        }

        unsafe extern "C" fn normalize_residency_argument_map<Proof: Clone + Encode + NormalizeContract>(normal: Context, arguments: Context) {
            let arguments = unsafe { &mut *arguments.cast::<SharedArguments<Proof>>() };
            let mut entries = Arc::make_mut(arguments).values_mut();
            unsafe {
                normalize_residency_arguments(normal, ptr::from_mut(&mut entries).cast(),
                    next_residency_argument::<Proof>, residency_normalization::<Proof>());
            }
        }

        unsafe extern "C" fn next_residency_argument<Proof>(cursor: Context) -> Context {
            let cursor = unsafe { &mut *cursor.cast::<std::collections::btree_map::ValuesMut<'_, Input, Residency<Output<Proof>>>>() };
            cursor.next().map_or(ptr::null_mut(), |value| ptr::from_mut(value).cast())
        }

        unsafe extern "C" fn normalize_residency_binding_map<Proof: Clone + Encode + NormalizeContract>(normal: Context, bindings: Context) {
            let normal = unsafe { &mut *normal.cast::<Normalizer>() };
            let bindings = unsafe { &mut *bindings.cast::<BTreeMap<ValueIdentity, Proof>>() };
            for proof in bindings.values_mut() { proof.normalize_contract(normal); }
        }

        unsafe extern "C" fn normalize_residency_clause(normal: Context, clause: Context) {
            let normal = unsafe { &mut *normal.cast::<Normalizer>() };
            let clause = unsafe { &mut *clause.cast::<Clause>() };
            *clause = normal.clause(clause);
        }

        use super::{Input, OutputKind, Part, Requirements, read_requirements, write_requirements};
        use crate::{
            codec::{Encode, ReadStatus, contracts::{self, Address, Bytes, Native, Read, Slot, Write, read_optional}},
            compiled_facts::{ValueIdentity, conditions::{Clause, Condition}},
        };
        use std::{cmp::Ordering, collections::{BTreeMap, BTreeSet}, ptr, sync::Arc};

        #[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
        pub(crate) enum Origin<Result> {
            Cpu,
            Gpu,
            Input(Input),
            Output(Result),
            TaskTransfer,
        }

        #[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
        pub(crate) enum Residency<Result> {
            // Absent is the empty solution. An empty origin set still means unknown residency.
            Absent,
            Origins(BTreeSet<Origin<Result>>),
            Selected(Box<Condition>, Box<Residency<Result>>, Box<Residency<Result>>),
        }

        impl<Result> Default for Residency<Result> {
            fn default() -> Self { Self::Origins(BTreeSet::new()) }
        }

        pub(crate) type Arguments<Proof> = BTreeMap<Input, Residency<Output<Proof>>>;
        pub(crate) type SharedArguments<Proof> = Arc<Arguments<Proof>>;

        #[derive(Clone)]
        pub(crate) struct Output<Proof> {
            pub(crate) function: String,
            pub(crate) kind: OutputKind,
            pub(crate) fields: Vec<Part>,
            pub(crate) arguments: SharedArguments<Proof>,
            pub(crate) bindings: BTreeMap<ValueIdentity, Proof>,
        }

        impl<Proof: Encode> PartialEq for Output<Proof> {
            fn eq(&self, other: &Self) -> bool { self.cmp(other).is_eq() }
        }
        impl<Proof: Encode> Eq for Output<Proof> {}
        impl<Proof: Encode> PartialOrd for Output<Proof> {
            fn partial_cmp(&self, other: &Self) -> Option<Ordering> { Some(self.cmp(other)) }
        }
        impl<Proof: Encode> Ord for Output<Proof> {
            fn cmp(&self, other: &Self) -> Ordering {
                (&self.function, &self.kind, &self.fields, &self.arguments)
                    .cmp(&(&other.function, &other.kind, &other.fields, &other.arguments))
                    .then_with(|| {
                        self.bindings.iter().map(|(id, proof)| (*id, proof.bytes()))
                            .cmp(other.bindings.iter().map(|(id, proof)| (*id, proof.bytes())))
                    })
            }
        }

        crate::codec::contracts::projected_record!(@ [(Proof: Native + Encode + Clone)], Output<Proof>,
            "bootstrap.contract_codec::contract_write_residency_output", "bootstrap.contract_codec::contract_read_residency_output", {
                function: String, kind: OutputKind, fields: Vec<Part>,
                arguments: SharedArguments<Proof>, bindings: BTreeMap<ValueIdentity, Proof>,
            }, {});

        #[derive(Clone)]
        pub(crate) struct Call<Proof> {
            pub(crate) function: String,
            pub(crate) arguments: SharedArguments<Proof>,
            pub(crate) bindings: BTreeMap<ValueIdentity, Proof>,
            pub(crate) path: Clause,
        }

        // A definition owns its requirements and direct calls.
        #[derive(Clone)]
        pub(crate) struct Contract<Proof> {
            pub(crate) required: Requirements,
            pub(crate) calls: Vec<Call<Proof>>,
        }

        impl<Proof> Default for Contract<Proof> {
            fn default() -> Self { Self { required: Requirements::new(), calls: Vec::new() } }
        }

        #[repr(u32)]
        enum OriginKind { Cpu, Gpu, Input, Output, TaskTransfer }

        #[repr(C)]
        struct OriginFields { input: Slot, output: Slot }

        #[repr(C)]
        struct OriginWriter { input: Write, output: Write }

        #[repr(C)]
        struct OriginReader { input: Read, output: Read }

        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_write_residency_origin"]
            fn write_origin(output: Slot, kind: OriginKind, fields: OriginFields, host: OriginWriter,
                append: unsafe extern "C" fn(Slot, *const u8, usize));
            #[link_name = "bootstrap.contract_codec::contract_read_residency_origin"]
            fn read_origin(input: Bytes, position: *mut usize, context: Slot, fields: OriginFields,
                host: OriginReader, kind: &mut OriginKind) -> ReadStatus;
        }

        impl<Result: Native> Native for Origin<Result> {
            fn empty() -> Self { Self::Cpu }

            unsafe fn write(&self, output: Slot) {
                let mut fields = OriginFields { input: ptr::null_mut(), output: ptr::null_mut() };
                let kind = match self {
                    Self::Cpu => OriginKind::Cpu,
                    Self::Gpu => OriginKind::Gpu,
                    Self::Input(input) => {
                        fields.input = contracts::address(input).cast_mut();
                        OriginKind::Input
                    }
                    Self::Output(output) => {
                        fields.output = contracts::address(output).cast_mut();
                        OriginKind::Output
                    }
                    Self::TaskTransfer => OriginKind::TaskTransfer,
                };
                let host = OriginWriter { input: contracts::write_value::<Input>, output: contracts::write_value::<Result> };
                unsafe { write_origin(output, kind, fields, host, contracts::append) };
            }

            unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                let (input, position) = unsafe { contracts::input(context) };
                let mut input_record = None::<Input>;
                let mut output_record = None::<Result>;
                let mut kind = OriginKind::Cpu;
                let fields = OriginFields {
                    input: contracts::slot(&mut input_record),
                    output: contracts::slot(&mut output_record),
                };
                let host = OriginReader { input: read_optional::<Input>, output: read_optional::<Result> };
                let status = unsafe { read_origin(input, position, context, fields, host, &mut kind) };
                if status == ReadStatus::Success {
                    *output = match kind {
                        OriginKind::Cpu => Self::Cpu,
                        OriginKind::Gpu => Self::Gpu,
                        OriginKind::Input => Self::Input(input_record.unwrap()),
                        OriginKind::Output => Self::Output(output_record.unwrap()),
                        OriginKind::TaskTransfer => Self::TaskTransfer,
                    };
                }
                status
            }
        }

        crate::codec::contracts::native_codecs!([Result], Origin<Result>);

        #[repr(u32)]
        enum ResidencyKind { Absent, Origins, Selected }

        #[repr(C)]
        #[derive(Default)]
        struct ResidencyFields { origins: Slot, when: Slot, yes: Slot, no: Slot }

        #[repr(C)]
        struct ResidencyWriter { origins: Write, when: Write, branch: Write }

        #[repr(C)]
        struct ResidencyReader { origins: Read, when: Read, branch: Read }

        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_write_residency"]
            fn write_residency(output: Slot, kind: ResidencyKind, fields: ResidencyFields, host: ResidencyWriter,
                append: unsafe extern "C" fn(Slot, *const u8, usize));
            #[link_name = "bootstrap.contract_codec::contract_read_residency"]
            fn read_residency(input: Bytes, position: *mut usize, context: Slot, fields: ResidencyFields,
                host: ResidencyReader, kind: &mut ResidencyKind) -> ReadStatus;
        }

        impl<Result: Native + Ord> Native for Residency<Result> {
            fn empty() -> Self { Self::Absent }

            unsafe fn write(&self, output: Slot) {
                let mut fields = ResidencyFields::default();
                let kind = match self {
                    Self::Absent => ResidencyKind::Absent,
                    Self::Origins(origins) => {
                        fields.origins = contracts::address(origins).cast_mut();
                        ResidencyKind::Origins
                    }
                    Self::Selected(when, yes, no) => {
                        fields.when = contracts::address(when.as_ref()).cast_mut();
                        fields.yes = contracts::address(yes.as_ref()).cast_mut();
                        fields.no = contracts::address(no.as_ref()).cast_mut();
                        ResidencyKind::Selected
                    }
                };
                let host = ResidencyWriter {
                    origins: contracts::write_value::<BTreeSet<Origin<Result>>>,
                    when: contracts::write_value::<Condition>,
                    branch: contracts::write_value::<Self>,
                };
                unsafe { write_residency(output, kind, fields, host, contracts::append) };
            }

            unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                let (input, position) = unsafe { contracts::input(context) };
                let mut origins = None::<BTreeSet<Origin<Result>>>;
                let mut when = None::<Box<Condition>>;
                let mut yes = None::<Box<Self>>;
                let mut no = None::<Box<Self>>;
                let fields = ResidencyFields {
                    origins: contracts::slot(&mut origins),
                    when: contracts::slot(&mut when),
                    yes: contracts::slot(&mut yes),
                    no: contracts::slot(&mut no),
                };
                let host = ResidencyReader {
                    origins: read_optional::<BTreeSet<Origin<Result>>>,
                    when: read_optional::<Box<Condition>>,
                    branch: read_optional::<Box<Self>>,
                };
                let mut kind = ResidencyKind::Absent;
                let status = unsafe { read_residency(input, position, context, fields, host, &mut kind) };
                if status == ReadStatus::Success {
                    *output = match kind {
                        ResidencyKind::Absent => Self::Absent,
                        ResidencyKind::Origins => Self::Origins(origins.unwrap()),
                        ResidencyKind::Selected => Self::Selected(when.unwrap(), yes.unwrap(), no.unwrap()),
                    };
                }
                status
            }
        }

        crate::codec::contracts::native_codecs!([(Result: Native + Ord)], Residency<Result>);

        crate::codec::contracts::native_codecs!([(Proof: Native + Encode + Clone)], Contract<Proof>);

        const _: () = {
            use crate::codec::ReadStatus;
            use crate::codec::contracts::{
                self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
            };
            #[repr(C)]
            struct Fields {
                required: Slot,
                calls: Slot,
            }
            #[repr(C)]
            struct Writer {
                required: WriteCallback,
                calls: WriteCallback,
            }
            #[repr(C)]
            struct Reader {
                required: ReadCallback,
                calls: ReadCallback,
            }
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_write_residency_contract"]
                fn write(output: Slot, fields: Fields, host: Writer);
                #[link_name = "bootstrap.contract_codec::contract_read_residency_contract"]
                fn read(context: Slot, fields: Fields, host: Reader) -> ReadStatus;
            }
            impl<Proof: Native + Encode + Clone> Native for Contract<Proof> {
                fn empty() -> Self {
                    Self::default()
                }
                unsafe fn write(&self, output: Slot) {
                    unsafe {
                        write(
                            output,
                            Fields {
                                required: contracts::address(&self.required).cast_mut(),
                                calls: contracts::address(&self.calls).cast_mut(),
                            },
                            Writer {
                                required: write_requirements,
                                calls: contracts::write_value::<Vec<Call<Proof>>>,
                            },
                        )
                    }
                }
                unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                    let mut required = Requirements::new();
                    let mut calls = <Vec<Call<Proof>> as Native>::empty();
                    let status = unsafe {
                        read(
                            context,
                            Fields {
                                required: contracts::slot(&mut required),
                                calls: contracts::slot(&mut calls),
                            },
                            Reader {
                                required: read_requirements,
                                calls: contracts::read_value::<Vec<Call<Proof>>>,
                            },
                        )
                    };
                    if status == ReadStatus::Success {
                        *output = Self { required, calls };
                    }
                    status
                }
            }
        };

        crate::codec::contracts::native_codecs!([(Proof: Native + Encode + Clone)], Call<Proof>);

        const _: () = {
            use crate::codec::ReadStatus;
            use crate::codec::contracts::{
                self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
            };
            #[repr(C)]
            struct Fields {
                function: Slot,
                arguments: Slot,
                bindings: Slot,
                path: Slot,
            }
            #[repr(C)]
            struct Writer {
                function: WriteCallback,
                arguments: WriteCallback,
                bindings: WriteCallback,
                path: WriteCallback,
            }
            #[repr(C)]
            struct Reader {
                function: ReadCallback,
                arguments: ReadCallback,
                bindings: ReadCallback,
                path: ReadCallback,
            }
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_write_residency_call"]
                fn write(output: Slot, fields: Fields, host: Writer);
                #[link_name = "bootstrap.contract_codec::contract_read_residency_call"]
                fn read(context: Slot, fields: Fields, host: Reader) -> ReadStatus;
            }
            impl<Proof: Native + Encode + Clone> Native for Call<Proof> {
                fn empty() -> Self {
                    Self {
                        function: String::new(),
                        arguments: <SharedArguments<Proof> as Native>::empty(),
                        bindings: BTreeMap::new(),
                        path: Clause::default(),
                    }
                }
                unsafe fn write(&self, output: Slot) {
                    let path = Condition::guard(self.path.clone());
                    unsafe {
                        write(
                            output,
                            Fields {
                                function: contracts::address(&self.function).cast_mut(),
                                arguments: contracts::address(&self.arguments).cast_mut(),
                                bindings: contracts::address(&self.bindings).cast_mut(),
                                path: contracts::address(&path).cast_mut(),
                            },
                            Writer {
                                function: contracts::write_value::<String>,
                                arguments: contracts::write_value::<SharedArguments<Proof>>,
                                bindings: contracts::write_value::<BTreeMap<ValueIdentity, Proof>>,
                                path: contracts::write_value::<Condition>,
                            },
                        )
                    }
                }
                unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                    let mut function = <String as Native>::empty();
                    let mut arguments = <SharedArguments<Proof> as Native>::empty();
                    let mut bindings = <BTreeMap<ValueIdentity, Proof> as Native>::empty();
                    let mut path = <Condition as Native>::empty();
                    let status = unsafe {
                        read(
                            context,
                            Fields {
                                function: contracts::slot(&mut function),
                                arguments: contracts::slot(&mut arguments),
                                bindings: contracts::slot(&mut bindings),
                                path: contracts::slot(&mut path),
                            },
                            Reader {
                                function: contracts::read_value::<String>,
                                arguments: contracts::read_value::<SharedArguments<Proof>>,
                                bindings: contracts::read_value::<BTreeMap<ValueIdentity, Proof>>,
                                path: contracts::read_value::<Condition>,
                            },
                        )
                    };
                    if status == ReadStatus::Success {
                        *output = Self {
                            function,
                            arguments,
                            bindings,
                            path: Clause::both(&Clause::default(), path.path(true)),
                        };
                    }
                    status
                }
            }
        };
    }

    pub(crate) unsafe extern "C" fn write_requirements(value: Address, output: Slot) {
        let required = unsafe { &*value.cast::<Requirements>() };
        let count = required.values().map(BTreeMap::len).sum();
        let entries = required.iter().flat_map(|(input, targets)| {
            targets.iter().map(move |(target, guards)| ((input, target), guards))
        });
        unsafe { contracts::write_entries(count, entries, output, write_requirement) }
    }

    type RequirementKey<'a> = (&'a Input, &'a Target);
    type GuardCursor<'a> = std::collections::btree_set::Iter<'a, Condition>;

    unsafe extern "C" fn write_requirement(value: Address, output: Slot) {
        let (key, guards) = unsafe { &*value.cast::<(RequirementKey<'_>, &BTreeSet<Condition>)>() };
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_write_requirement"]
            fn write(
                key: Address, guards: Slot, output: Slot,
                next: unsafe extern "C" fn(Slot) -> Address,
                key_write: WriteCallback, condition_write: WriteCallback,
                append: unsafe extern "C" fn(Slot, *const u8, usize),
            );
        }
        unsafe {
            write(
                contracts::address(key), contracts::slot(&mut guards.iter()), output,
                next_guard, write_requirement_key, contracts::write_value::<Condition>, contracts::append,
            )
        }
    }

    unsafe extern "C" fn next_guard(cursor: Slot) -> Address {
        unsafe { &mut *cursor.cast::<GuardCursor<'_>>() }.next()
            .map_or(std::ptr::null(), contracts::address)
    }

    unsafe extern "C" fn write_requirement_key(value: Address, output: Slot) {
        let (input, target) = unsafe { *value.cast::<RequirementKey<'_>>() };
        unsafe {
            contracts::write_pair_with(
                contracts::address(input), contracts::address(target), output,
                contracts::write_value::<Input>, contracts::write_value::<Target>,
            )
        }
    }

    pub(crate) unsafe extern "C" fn read_requirements(context: Slot, output: Slot) -> ReadStatus {
        unsafe { contracts::read_entries(context, output, read_requirement) }
    }

    unsafe extern "C" fn read_requirement(context: Slot, output: Slot) -> ReadStatus {
        type Entry = ((Input, Target), BTreeSet<Condition>);
        let mut entry = Entry::empty();
        let status = unsafe { Entry::read(context, &mut entry) };
        if status == ReadStatus::Success {
            let ((input, target), guards) = entry;
            unsafe { &mut *output.cast::<Requirements>() }.entry(input).or_default().insert(target, guards);
        }
        status
    }

    // Physical construction for the original public contract wire.
    crate::codec::contracts::codec!(Part);

    const _: () = {
        use crate::codec::ReadStatus;
        use crate::codec::contracts::{
            self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
        };
        #[repr(C)]
        struct Reader {
            field: ReadCallback,
            elements: ReadCallback,
            selected: ReadCallback,
        }
        unsafe extern "C" fn build_field(context: Slot, destination: Slot) -> ReadStatus {
            let mut field = <usize as Native>::empty();
            #[repr(C)]
            struct Fields {
                field: Slot,
            }
            #[repr(C)]
            struct Host {
                field: ReadCallback,
            }
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_read_residency_part_field"]
                fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
            }
            let status = unsafe {
                payload(
                    context,
                    Fields {
                        field: contracts::slot(&mut field),
                    },
                    Host {
                        field: contracts::read_value::<usize>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            unsafe {
                *destination.cast::<Part>() = Part::Field(field);
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn build_elements(_context: Slot, destination: Slot) -> ReadStatus {
            unsafe {
                *destination.cast::<Part>() = Part::Elements;
            }
            ReadStatus::Success
        }
        #[repr(C)]
        struct Selection { index: Slot }

        #[repr(C)]
        struct SelectionReader { index: ReadCallback }

        unsafe fn read_selection<T: Native>(context: Slot, destination: Slot, make: impl FnOnce(T) -> Part) -> ReadStatus {
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_read_residency_part_selected"]
                fn payload(context: Slot, fields: Selection, host: SelectionReader) -> ReadStatus;
            }
            let mut index = T::empty();
            let status = unsafe {
                payload(context, Selection { index: contracts::slot(&mut index) },
                    SelectionReader { index: contracts::read_value::<T> })
            };
            if status == ReadStatus::Success {
                unsafe { *destination.cast::<Part>() = make(index); }
            }
            status
        }

        unsafe extern "C" fn build_selected(context: Slot, destination: Slot) -> ReadStatus {
            unsafe { read_selection(context, destination, Part::Selected) }
        }

        #[repr(C)]
        struct SelectionWriter { index: WriteCallback }

        unsafe fn write_selection<T: Native>(output: Slot, selection: &T) {
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_write_residency_part_selected"]
                fn write(output: Slot, fields: Selection, host: SelectionWriter,
                    append: unsafe extern "C" fn(Slot, *const u8, usize));
            }
            unsafe {
                write(output, Selection { index: contracts::address(selection).cast_mut() },
                    SelectionWriter { index: contracts::write_value::<T> }, contracts::append);
            }
        }
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_read_residency_part"]
            fn read(
                input: contracts::Bytes,
                position: *mut usize,
                context: Slot,
                output: Slot,
                host: Reader,
            ) -> ReadStatus;
        }
        impl Native for Part {
            fn empty() -> Self {
                Self::Elements
            }
            unsafe fn write(&self, destination: Slot) {
                match self {
                    Self::Field(field) => {
                        #[repr(C)]
                        struct Fields {
                            field: Slot,
                        }
                        #[repr(C)]
                        struct Host {
                            field: WriteCallback,
                        }
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_residency_part_field"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Host,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                destination,
                                Fields {
                                    field: contracts::address(field).cast_mut(),
                                },
                                Host {
                                    field: contracts::write_value::<usize>,
                                },
                                contracts::append,
                            )
                        }
                    }
                    Self::Elements => {
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_residency_part_elements"]
                            fn write(
                                output: Slot,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe { write(destination, contracts::append) }
                    }
                    Self::Selected(index) => unsafe { write_selection(destination, index); },
                }
            }
            unsafe fn read(context: Slot, destination: &mut Self) -> ReadStatus {
                let (bytes, position) = unsafe { contracts::input(context) };
                unsafe {
                    read(
                        bytes,
                        position,
                        context,
                        contracts::slot(destination),
                        Reader {
                            field: build_field,
                            elements: build_elements,
                            selected: build_selected,
                        },
                    )
                }
            }
        }
    };

    crate::codec::contracts::projected_record!(Input,
        "bootstrap.contract_codec::contract_write_residency_input", "bootstrap.contract_codec::contract_read_residency_input", {
            parameter: usize,
            fields: Vec<Part>,
        });

    crate::codec::contracts::codec!(OutputKind);

    const _: () = {
        use crate::codec::ReadStatus;
        use crate::codec::contracts::{
            self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
        };
        #[repr(C)]
        struct Reader {
            returned: ReadCallback,
            written: ReadCallback,
        }
        unsafe extern "C" fn build_returned(_context: Slot, destination: Slot) -> ReadStatus {
            unsafe {
                *destination.cast::<OutputKind>() = OutputKind::Returned;
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn build_written(context: Slot, destination: Slot) -> ReadStatus {
            let mut parameter = <usize as Native>::empty();
            #[repr(C)]
            struct Fields {
                parameter: Slot,
            }
            #[repr(C)]
            struct Host {
                parameter: ReadCallback,
            }
            unsafe extern "C" {
                #[link_name = "bootstrap.contract_codec::contract_read_residency_output_kind_written"]
                fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
            }
            let status = unsafe {
                payload(
                    context,
                    Fields {
                        parameter: contracts::slot(&mut parameter),
                    },
                    Host {
                        parameter: contracts::read_value::<usize>,
                    },
                )
            };
            if status != ReadStatus::Success {
                return status;
            }
            unsafe {
                *destination.cast::<OutputKind>() = OutputKind::Written(parameter);
            }
            ReadStatus::Success
        }
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_codec::contract_read_residency_output_kind"]
            fn read(
                input: contracts::Bytes,
                position: *mut usize,
                context: Slot,
                output: Slot,
                host: Reader,
            ) -> ReadStatus;
        }
        impl Native for OutputKind {
            fn empty() -> Self {
                Self::Returned
            }
            unsafe fn write(&self, destination: Slot) {
                match self {
                    Self::Returned => {
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_residency_output_kind_returned"]
                            fn write(
                                output: Slot,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe { write(destination, contracts::append) }
                    }
                    Self::Written(parameter) => {
                        #[repr(C)]
                        struct Fields {
                            parameter: Slot,
                        }
                        #[repr(C)]
                        struct Host {
                            parameter: WriteCallback,
                        }
                        unsafe extern "C" {
                            #[link_name = "bootstrap.contract_codec::contract_write_residency_output_kind_written"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Host,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                destination,
                                Fields {
                                    parameter: contracts::address(parameter).cast_mut(),
                                },
                                Host {
                                    parameter: contracts::write_value::<usize>,
                                },
                                contracts::append,
                            )
                        }
                    }
                }
            }
            unsafe fn read(context: Slot, destination: &mut Self) -> ReadStatus {
                let (bytes, position) = unsafe { contracts::input(context) };
                unsafe {
                    read(
                        bytes,
                        position,
                        context,
                        contracts::slot(destination),
                        Reader {
                            returned: build_returned,
                            written: build_written,
                        },
                    )
                }
            }
        }
    };
}
