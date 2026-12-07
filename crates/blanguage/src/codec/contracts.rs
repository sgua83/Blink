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
    pub(crate) enum ElementFacts<Result> {
        #[default]
        Unknown,
        Input(Condition),
        Known(Box<Result>),
        Cleanup(Condition),
        Common(Box<ElementFacts<Result>>, Box<ElementFacts<Result>>),
        Selected(Box<Condition>, Box<ElementFacts<Result>>, Box<ElementFacts<Result>>),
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

    impl<Proof> Drop for ElementProofs<Proof> {
        fn drop(&mut self) {
            unsafe { release(ElementProofTree::borrowed_mut(self), release_proof::<Proof>) };
        }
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
