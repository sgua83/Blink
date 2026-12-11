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
pub(crate) fn empty<T: Native>() -> T {
    T::empty()
}

pub(crate) fn encode<T: Native>(value: &T, writer: &mut Writer) {
    unsafe { value.write(slot(writer)) }
}

#[cfg(feature = "linker")]
pub(crate) type ReleaseRelation = unsafe extern "C" fn(Address);

#[cfg(feature = "linker")]
pub(crate) struct Relations<const INDEXED: bool> {
    state: Slot,
}

#[cfg(feature = "linker")]
impl<const INDEXED: bool> Default for Relations<INDEXED> {
    fn default() -> Self { Self { state: ptr::null_mut() } }
}

#[cfg(feature = "linker")]
pub(crate) type EncodedRelations = Relations<true>;

#[cfg(feature = "linker")]
pub(crate) type DecodedRelations = Relations<false>;

#[cfg(feature = "linker")]
impl<const INDEXED: bool> Relations<INDEXED> {
    pub(crate) fn writable(&mut self, _: ReleaseRelation) -> Slot { slot(&mut self.state) }

    pub(crate) fn clear(&mut self) {
        unsafe extern "C" {
            #[link_name = "bootstrap.contract_borrow_codec::contract_clear_relations"]
            fn clear(tables: Slot, indexed: u32);
        }
        if !self.state.is_null() { unsafe { clear(slot(&mut self.state), u32::from(INDEXED)) }; }
    }
}

#[cfg(feature = "linker")]
impl<const INDEXED: bool> Drop for Relations<INDEXED> {
    fn drop(&mut self) { self.clear(); }
}

#[cfg(feature = "linker")]
unsafe extern "C" fn no_release(_: Address) {}

#[cfg(feature = "linker")]
pub(crate) unsafe fn encoded_tables(output: Slot) -> Slot {
    slot(unsafe { &mut *ptr::addr_of_mut!((*output.cast::<Writer>()).1.state) })
}

#[cfg(feature = "linker")]
pub(crate) unsafe fn decoded_tables(context: Slot) -> Slot {
    unsafe { reading::decoded_relations(context, no_release) }
}

#[cfg(feature = "linker")]
pub(crate) unsafe extern "C" fn writer_slice(output: Slot) -> Bytes {
    let bytes = unsafe { &(*output.cast::<Writer>()).0 };
    Bytes { data: bytes.as_ptr(), count: bytes.len() }
}

#[cfg(feature = "linker")]
pub(crate) unsafe extern "C" fn writer_truncate(output: Slot, len: usize) {
    unsafe { (*output.cast::<Writer>()).0.truncate(len) };
}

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
#[cfg(feature = "linker")]
unsafe extern "C" fn read_proof<T: Native>(context: Slot, output: Slot) -> ReadStatus {
    let mut value = T::empty();
    let status = unsafe { T::read(context, &mut value) };
    if status == ReadStatus::Success { unsafe { output.cast::<T>().write(value) }; }
    status
}
#[cfg(feature = "linker")]
unsafe extern "C" fn read_payload<T: Native>(context: Slot, output: Slot) -> ReadStatus {
    let mut value = Box::new(T::empty());
    let status = unsafe { T::read(context, value.as_mut()) };
    if status == ReadStatus::Success { unsafe { output.cast::<*mut T>().write(Box::into_raw(value)) }; }
    status
}
#[cfg(feature = "linker")]
pub(crate) unsafe extern "C" fn release_value<T>(value: Slot) {
    unsafe { ptr::drop_in_place(value.cast::<T>()) };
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
    #[link_name = "codec.value_format::contract_write_u8"]
    fn write_u8(value: u8, output: Slot, append: unsafe extern "C" fn(Slot, *const u8, usize));
    #[link_name = "codec.value_format::contract_read_u8"]
    fn read_u8(input: Bytes, position: *mut usize, output: *mut u8) -> ReadStatus;
    #[link_name = "codec.value_format::contract_write_u16"]
    fn write_u16(value: u16, output: Slot, append: unsafe extern "C" fn(Slot, *const u8, usize));
    #[link_name = "codec.value_format::contract_read_u16"]
    fn read_u16(input: Bytes, position: *mut usize, output: *mut u16) -> ReadStatus;
    #[link_name = "codec.value_format::contract_write_u32"]
    fn write_u32(value: u32, output: Slot, append: unsafe extern "C" fn(Slot, *const u8, usize));
    #[link_name = "codec.value_format::contract_read_u32"]
    fn read_u32(input: Bytes, position: *mut usize, output: *mut u32) -> ReadStatus;
    #[link_name = "codec.value_format::contract_write_u64"]
    fn write_u64(value: u64, output: Slot, append: unsafe extern "C" fn(Slot, *const u8, usize));
    #[link_name = "codec.value_format::contract_read_u64"]
    fn read_u64(input: Bytes, position: *mut usize, output: *mut u64) -> ReadStatus;
    #[link_name = "codec.value_format::contract_write_usize"]
    fn write_usize(value: usize, output: Slot, append: unsafe extern "C" fn(Slot, *const u8, usize));
    #[link_name = "codec.value_format::contract_read_usize"]
    fn read_usize(input: Bytes, position: *mut usize, output: *mut usize) -> ReadStatus;
    #[link_name = "codec.value_format::contract_write_bool"]
    fn write_bool(value: u32, output: Slot, append: unsafe extern "C" fn(Slot, *const u8, usize));
    #[link_name = "codec.value_format::contract_read_bool"]
    fn read_bool(input: Bytes, position: *mut usize, output: *mut u32) -> ReadStatus;
    #[link_name = "codec.value_format::contract_write_text"]
    fn write_text(value: Bytes, output: Slot, append: unsafe extern "C" fn(Slot, *const u8, usize));
    #[link_name = "codec.value_format::contract_read_text"]
    fn read_text(input: Bytes, position: *mut usize, context: Slot, output: Slot,
        text: unsafe extern "C" fn(Slot, Slot, Bytes) -> ReadStatus) -> ReadStatus;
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
    fn empty() -> Self { (A::empty(), B::empty()) }
    unsafe fn write(&self, output: Slot) {
        unsafe { write_pair_with(address(&self.0), address(&self.1), output, write_value::<A>, write_value::<B>) }
    }
    unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
        unsafe {
            read_pair(context, PairFields { first: slot(&mut output.0), second: slot(&mut output.1) },
                PairReader { first: read_value::<A>, second: read_value::<B> })
        }
    }
}
impl<T: Native + Ord> Native for BTreeSet<T> {
    fn empty() -> Self { BTreeSet::new() }
    unsafe fn write(&self, output: Slot) { unsafe { write_iter(self.iter(), self.len(), output) } }
    unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
        unsafe { read_elements(context, &mut |value| { output.insert(value); }) }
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
    unsafe { write_pair_with(address(*key), address(*value), output, write_value::<K>, write_value::<V>) }
}
impl<K: Native + Ord, V: Native> Native for BTreeMap<K, V> {
    fn empty() -> Self { BTreeMap::new() }
    unsafe fn write(&self, output: Slot) {
        unsafe { write_entries(self.len(), self.iter(), output, write_entry::<K, V>) }
    }
    unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
        unsafe { read_elements(context, &mut |(key, value)| { output.insert(key, value); }) }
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
    fn empty() -> Self { 0 }
    unsafe fn write(&self, output: Slot) { unsafe { write_u8(*self, output, append) } }
    unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
        let (bytes, position) = unsafe { input(context) };
        unsafe { read_u8(bytes, position, output) }
    }
}
impl Native for u16 {
    fn empty() -> Self { 0 }
    unsafe fn write(&self, output: Slot) { unsafe { write_u16(*self, output, append) } }
    unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
        let (bytes, position) = unsafe { input(context) };
        unsafe { read_u16(bytes, position, output) }
    }
}
impl Native for u32 {
    fn empty() -> Self { 0 }
    unsafe fn write(&self, output: Slot) { unsafe { write_u32(*self, output, append) } }
    unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
        let (bytes, position) = unsafe { input(context) };
        unsafe { read_u32(bytes, position, output) }
    }
}
impl Native for u64 {
    fn empty() -> Self { 0 }
    unsafe fn write(&self, output: Slot) { unsafe { write_u64(*self, output, append) } }
    unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
        let (bytes, position) = unsafe { input(context) };
        unsafe { read_u64(bytes, position, output) }
    }
}
impl Native for usize {
    fn empty() -> Self { 0 }
    unsafe fn write(&self, output: Slot) { unsafe { write_usize(*self, output, append) } }
    unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
        let (bytes, position) = unsafe { input(context) };
        unsafe { read_usize(bytes, position, output) }
    }
}
impl Native for bool {
    fn empty() -> Self { false }
    unsafe fn write(&self, output: Slot) { unsafe { write_bool(u32::from(*self), output, append) } }
    unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
        let (bytes, position) = unsafe { input(context) };
        let mut value = 0u32;
        let status = unsafe { read_bool(bytes, position, &mut value) };
        if status == ReadStatus::Success { *output = value != 0; }
        status
    }
}
impl Native for String {
    fn empty() -> Self { String::new() }
    unsafe fn write(&self, output: Slot) {
        unsafe { write_text(Bytes { data: self.as_ptr(), count: self.len() }, output, append) }
    }
    unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
        let (bytes, position) = unsafe { input(context) };
        unsafe { read_text(bytes, position, context, slot(output), reading::native_text) }
    }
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

pub(crate) unsafe fn write_pair_with(
    first: Address, second: Address, output: Slot, a: Write, b: Write,
) {
    unsafe { write_pair(output, PairFields { first: first.cast_mut(), second: second.cast_mut() }, PairWriter { first: a, second: b }) }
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
    use super::{self as contracts, Address, Bytes, Native, Read, ReadStatus, Slot, Write, read_payload, read_proof, release_value};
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
        "bootstrap.contract_value_codec::contract_write_value", "bootstrap.contract_value_codec::contract_read_value", {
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
        "codec.value_format::contract_write_triple", "codec.value_format::contract_read_triple", {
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
        "bootstrap.contract_value_codec::contract_write_data_payload", "bootstrap.contract_value_codec::contract_read_data_payload", {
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

    unsafe extern "C" {
        #[link_name = "bootstrap.contract_value_codec::contract_write_element_facts"]
        fn write_element_facts(source: Address, output: Slot, write_result: Write, write_when: Write,
            write_child: Write, append: unsafe extern "C" fn(Slot, *const u8, usize));
        #[link_name = "bootstrap.contract_value_codec::contract_read_element_facts"]
        fn read_element_facts(input: Bytes, position: *mut usize, context: Slot, output: Slot,
            read_result: Read, read_when: Read, read_boxed_when: Read, read_child: Read,
            drop_when: unsafe extern "C" fn(Slot), drop_child: unsafe extern "C" fn(Slot)) -> ReadStatus;
        #[link_name = "bootstrap.contract_value_codec::contract_write_data_layout"]
        fn write_data_layout(source: Address, value_size: usize, output: Slot,
            value: Write, append: unsafe extern "C" fn(Slot, *const u8, usize));
        #[link_name = "bootstrap.contract_value_codec::contract_read_data_layout"]
        fn read_data_layout(input: Bytes, position: *mut usize, context: Slot, output: Slot,
            value_size: usize, read_value: Read, drop_value: unsafe extern "C" fn(Slot)) -> ReadStatus;
    }

    impl<Result: Native> Native for ElementFacts<Result> {
        fn empty() -> Self { Self::Unknown }

        unsafe fn write(&self, output: Slot) {
            unsafe {
                write_element_facts(contracts::address(self), output, contracts::write_value::<Result>,
                    contracts::write_value::<Condition>, contracts::write_value::<Self>, contracts::append);
            }
        }

        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            let (input, position) = unsafe { contracts::input(context) };
            let mut decoded = MaybeUninit::<Self>::uninit();
            let status = unsafe {
                read_element_facts(input, position, context, decoded.as_mut_ptr().cast(),
                    read_payload::<Result>, read_proof::<Condition>, read_payload::<Condition>,
                    read_payload::<Self>, release_value::<Box<Condition>>, release_value::<Box<Self>>)
            };
            if status == ReadStatus::Success { *output = unsafe { decoded.assume_init() }; }
            status
        }
    }

    crate::codec::contracts::native_codecs!([Result], ElementFacts<Result>);

    #[derive(Clone)]
    #[repr(C, u32)]
    pub(crate) enum DataLayout<Proof> {
        Declared = 0,
        Parameter { parameter: usize, stride: Value<Proof>, offset: Value<Proof> } = 1,
    }

    impl<Proof: Native> Native for DataLayout<Proof> {
        fn empty() -> Self { Self::Declared }

        unsafe fn write(&self, output: Slot) {
            unsafe {
                write_data_layout(contracts::address(self), size_of::<Value<Proof>>(), output,
                    contracts::write_value::<Value<Proof>>, contracts::append);
            }
        }

        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            let (input, position) = unsafe { contracts::input(context) };
            let mut decoded = MaybeUninit::<Self>::uninit();
            let status = unsafe {
                read_data_layout(input, position, context, decoded.as_mut_ptr().cast(),
                    size_of::<Value<Proof>>(), read_proof::<Value<Proof>>, release_value::<Value<Proof>>)
            };
            if status == ReadStatus::Success { *output = unsafe { decoded.assume_init() }; }
            status
        }
    }

    crate::codec::contracts::native_codecs!([Proof], DataLayout<Proof>);

    unsafe extern "C" {
        #[link_name = "bootstrap.contract_value_codec::contract_write_returned"]
        fn write_returned(source: Address, output: Slot, write_value: Write, write_dataset: Write,
            write_owned_value: Write, append: unsafe extern "C" fn(Slot, *const u8, usize));
        #[link_name = "bootstrap.contract_value_codec::contract_read_returned"]
        fn read_returned(input: Bytes, position: *mut usize, context: Slot, output: Slot,
            read_value: Read, read_dataset: Read, read_owned_value: Read) -> ReadStatus;
    }

    impl<Proof: Native, Owner: Native, Place, Residency: Native, Prefixes: Native, Position> Native for Returned<Proof, Owner, Place, Residency, Prefixes, Position> {
        fn empty() -> Self { Self::Unit }

        unsafe fn write(&self, output: Slot) {
            unsafe {
                write_returned(contracts::address(self), output, contracts::write_value::<Value<Proof>>,
                    contracts::write_value::<Data<Proof, Owner, Place, Residency, Prefixes, Position>>,
                    contracts::write_value::<OwnedValue<Proof, Owner, Place, Residency, Prefixes, Position>>,
                    contracts::append);
            }
        }

        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            let (input, position) = unsafe { contracts::input(context) };
            let mut returned = MaybeUninit::<Self>::uninit();
            let status = unsafe {
                read_returned(input, position, context, returned.as_mut_ptr().cast(),
                    read_payload::<Value<Proof>>,
                    read_payload::<Data<Proof, Owner, Place, Residency, Prefixes, Position>>,
                    read_payload::<OwnedValue<Proof, Owner, Place, Residency, Prefixes, Position>>)
            };
            if status == ReadStatus::Success { *output = unsafe { returned.assume_init() }; }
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

    unsafe extern "C" {
        #[link_name = "bootstrap.contract_borrow_codec::contract_write_ownership"]
        fn write_ownership(source: Address, output: Slot, append: unsafe extern "C" fn(Slot, *const u8, usize));
        #[link_name = "bootstrap.contract_borrow_codec::contract_read_ownership"]
        fn read_ownership(input: Bytes, position: *mut usize, output: Slot) -> ReadStatus;
    }

    impl<Presence> Native for Ownership<Presence> {
        fn empty() -> Self { Self::Owned }

        unsafe fn write(&self, output: Slot) {
            unsafe { write_ownership(contracts::address(self), output, contracts::append) };
        }

        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            let (input, position) = unsafe { contracts::input(context) };
            unsafe { read_ownership(input, position, contracts::slot(output)) }
        }
    }

    crate::codec::contracts::native_codecs!([(Presence)], Ownership<Presence>);
}

#[cfg(feature = "linker")]
pub(crate) mod element_proofs {
    use super::{Address, Bytes, Native, Read, ReadStatus, Slot, Write, append, input, read_elements, read_proof, release_value, write_value};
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
        rows: OrderedEdgeTree,
        owned: PhantomData<Proof>,
    }

    unsafe impl<Proof: Send> Send for ElementProofs<Proof> {}
    unsafe impl<Proof: Sync> Sync for ElementProofs<Proof> {}

    impl<Proof> Default for ElementProofs<Proof> {
        fn default() -> Self {
            Self { rows: OrderedEdgeTree::default(), owned: PhantomData }
        }
    }

    #[derive(Default)]
    #[repr(C)]
    pub(crate) struct ElementProofTree {
        owner: Address,
        pub(super) stride: usize,
        pub(super) value: usize,
    }

    #[repr(C)]
    #[derive(Clone)]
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

    impl<Proof> ElementProofs<Proof> {
        pub(crate) fn get(&self, binding: &usize) -> Option<&Proof> {
            let row = unsafe { find(ElementProofTree::borrowed(self), *binding, 0) }.row;
            unsafe { row.cast::<ElementProofRow<Proof>>().as_ref() }.map(|row| &row.proof)
        }

        pub(crate) unsafe fn visit(&self, context: Slot, visitor: Visit) {
            unsafe { visit(ElementProofTree::borrowed(self), context, visitor) };
        }
    }

    impl<Proof: Clone> Clone for ElementProofs<Proof> {
        fn clone(&self) -> Self {
            unsafe extern "C" fn clone_row<Proof: Clone>(_: Address, input: Address, output: Slot) {
                unsafe { output.cast::<ElementProofRow<Proof>>().write((&*input.cast::<ElementProofRow<Proof>>()).clone()) };
            }
            let mut output = Self::default();
            unsafe {
                clone_owned_tree(&self.rows, &mut output.rows, size_of::<ElementProofCell<Proof>>(),
                    ptr::null(), clone_row::<Proof>);
            }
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
                    release_value::<Proof>)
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
        #[link_name = "bootstrap.element_proofs::write_prefix_fields"]
        fn write_prefix_fields(tree: ElementProofTree, output: Slot, write_value: Write,
            append: unsafe extern "C" fn(Slot, *const u8, usize));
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
        pub(crate) fn tree_for(owner: *const OrderedEdgeTree) -> ElementProofTree {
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
            unsafe { release(Self::tree_for(ptr::from_mut(&mut self.rows)), release_value::<Value>) };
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
            unsafe { write_prefix_fields(self.tree(), output, write_value::<Value>, append) };
        }

        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            unsafe { read_elements(context, &mut |(word, value)| { *output.field(word) = value; }) }
        }
    }

    impl<Proof> Drop for ElementProofs<Proof> {
        fn drop(&mut self) {
            unsafe { release(ElementProofTree::borrowed_mut(self), release_value::<Proof>) };
        }
    }
}

#[cfg(feature = "linker")]
pub(crate) trait NormalizeContract {
    fn normalize_contract(&mut self, normal: &mut crate::compiled_facts::contract::Normalizer);
}

#[cfg(feature = "linker")]
pub(crate) mod borrow {
    use super::{Address, Bytes, Native, NormalizeContract, Read, Slot, TaskProjection, Write, append, input, slot, write_value};
    use crate::{codec::ReadStatus, compiled_facts::{Selector, ValueIdentity, conditions::{self, Clause}, contract::Normalizer}, ir::Ty};
    use std::sync::Arc;
    use storage::{BorrowEdgeGroup, BorrowEdgeKey, EdgeKey, EdgePayload, EdgeTree};

    #[repr(u32)]
    pub(crate) enum BorrowEdgeMode { Union, Canonical }

    // B owns the retained handles. Typed callbacks borrow them for the duration
    // of the call under the Clause pointer ABI.
    pub(crate) type EdgeArgument = std::mem::ManuallyDrop<Clause>;

    #[repr(C)]
    pub(crate) struct BorrowEdgeMerge {
        compare: unsafe extern "C" fn(*const std::ffi::c_void, *const std::ffi::c_void) -> i32,
        key: EdgeKey,
        normal: *mut Normalizer,
    }

    impl BorrowEdgeMerge {
        pub(crate) fn new<K: BorrowEdgeKey>(key: EdgeKey, normal: *mut Normalizer) -> Self {
            Self { compare: K::COMPARE, key, normal }
        }
    }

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

    /// # Safety
    /// Implementors must lay out their `EdgeTree<S>` (`OrderedEdgeTree`) at byte offset 0.
    pub(crate) unsafe trait CompiledSources<S: BorrowEdgeKey> {}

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
                for (key, value) in entries {
                    let moved = unsafe {
                        super::merge_borrow_edge(output.writable_group(), std::ptr::from_ref(&key).cast(), &value,
                            super::BorrowEdgeMode::Canonical, super::BorrowEdgeMerge::new::<K>(K::MOVE, std::ptr::null_mut()))
                    };
                    if moved != 0 { std::mem::forget(key); }
                }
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

        pub(crate) use super::super::release_value as drop_edge_key;

        pub(crate) unsafe extern "C" fn clone_edge_key<K: Clone>(input: *const std::ffi::c_void, slot: *mut std::ffi::c_void) {
            unsafe { slot.cast::<K>().write((&*input.cast::<K>()).clone()) };
        }

    }

    pub(crate) trait PublishedRelation: Native + Ord {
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
    #[repr(C, u32)]
    pub(crate) enum Source<Borrow, Origin, Relation, Guard, Completion> {
        Data(ValueIdentity) = 0,
        Parameter(ValueIdentity, Vec<Option<Selector>>) = 1,
        Unresolved = 2,
        // 实际变体分支在此槽没有view；区别于尚未知的来源。
        Inactive = 3,
        // Explicit CPU address producers with no Blink data owner.
        External = 4,
        Position(Arc<Origin>) = 5,
        Element { parent: Box<Borrow>, fields: Vec<usize>, index: Option<Selector> } = 6,
        Projection { parent: Box<Borrow>, fields: Vec<usize> } = 7,
        // The address value held by one input storage component, not its location owner.
        Contents { origin: Arc<Origin>, word: u32 } = 8,
        Relation(Arc<Relation>, usize) = 9,
        Task { captures: Box<Borrow>, outputs: Vec<Borrow>, initialized: Box<Borrow>, guards: Vec<Guard>, completions: Vec<Completion> } = 10,
        TaskOutput { task: Box<Borrow>, projection: TaskProjection } = 11,
    }

    pub(crate) trait PublishedOrigin: Native + Clone {
        unsafe extern "C" fn write_arc(value: Address, output: Slot);
        unsafe extern "C" fn read_arc(context: Slot, output: Slot) -> ReadStatus;
    }

    crate::codec::contracts::native_codecs!(
        [(Borrow: Native, Origin: PublishedOrigin, Relation: PublishedRelation, Guard: Native, Completion: Native)],
        Source<Borrow, Origin, Relation, Guard, Completion>
    );

    crate::codec::contracts::projected_record!(@ [Borrow], TaskCompletion<Borrow>,
        "bootstrap.contract_value_codec::contract_write_task_completion", "bootstrap.contract_value_codec::contract_read_task_completion", {
            offset: u32,
            result: Ty,
            layout: Ty,
            task: Borrow,
            parent: Option<(usize, usize)>,
        }, {});

    #[repr(C)]
    pub(super) struct DecodedRelation { pub(super) status: ReadStatus, pub(super) graph: Address }

    unsafe extern "C" fn build_relation<Relation: PublishedRelation>(context: Slot) -> DecodedRelation {
        let mut graph = <Relation as Native>::empty();
        let status = unsafe { <Relation as Native>::read(context, &mut graph) };
        if status != ReadStatus::Success { return DecodedRelation { status, graph: std::ptr::null() }; }
        DecodedRelation { status, graph: Arc::into_raw(Arc::new(graph)).cast() }
    }
    unsafe extern "C" fn compare_relation<Relation: PublishedRelation>(key: Address, row: Address) -> i32 {
        let other = unsafe { *row.cast::<*const Relation>() };
        unsafe { (&*key.cast::<Relation>()).cmp(&*other) as i32 }
    }
    unsafe extern "C" fn release_relation<Relation: PublishedRelation>(graph: Address) {
        unsafe { drop(Arc::from_raw(graph.cast::<Relation>())) };
    }
    unsafe extern "C" {
        #[link_name = "bootstrap.contract_borrow_codec::contract_write_borrow_source"]
        fn write_source(source: Address, payload_offset: usize, id_size: usize, vec_size: usize, output: Slot,
            write_id: Write, write_indices: Write, write_origin: Write, write_borrow: Write,
            write_fields: Write, write_index: Write, write_outputs: Write, write_guards: Write,
            write_completions: Write, write_projection: Write,
            append: unsafe extern "C" fn(Slot, *const u8, usize));
        #[link_name = "bootstrap.contract_borrow_codec::contract_write_borrow_source_relation"]
        fn write_relation(output: Slot, tables: Slot, graph: Address, root: usize,
            compare: unsafe extern "C" fn(Address, Address) -> i32,
            write: Write, release: super::ReleaseRelation,
            output_bytes: unsafe extern "C" fn(Slot) -> Bytes,
            append: unsafe extern "C" fn(Slot, *const u8, usize));
        #[link_name = "bootstrap.contract_borrow_codec::contract_read_borrow_source"]
        fn read_source(input: Bytes, position: *mut usize, context: Slot, tables: Slot,
            output: Slot, payload_offset: usize, id_size: usize, vec_size: usize,
            out_graph: &mut Address, out_root: &mut usize,
            read_id: Read, read_indices: Read, read_origin: Read, read_borrow: Read,
            read_fields: Read, read_index: Read, read_outputs: Read, read_guards: Read,
            read_completions: Read, read_projection: Read,
            read_relation: unsafe extern "C" fn(Slot) -> DecodedRelation,
            release_relation: super::ReleaseRelation,
            drop_origin: unsafe extern "C" fn(Slot), drop_borrow: unsafe extern "C" fn(Slot),
            drop_fields: unsafe extern "C" fn(Slot), drop_outputs: unsafe extern "C" fn(Slot),
            drop_guards: unsafe extern "C" fn(Slot)) -> ReadStatus;
    }

    impl<Borrow: Native, Origin: PublishedOrigin, Relation: PublishedRelation, Guard: Native, Completion: Native> Native
        for Source<Borrow, Origin, Relation, Guard, Completion>
    {
        fn empty() -> Self { Self::Unresolved }
        unsafe fn write(&self, destination: Slot) {
            if let Self::Relation(graph, root) = self {
                let selected = Arc::into_raw(Arc::clone(graph));
                unsafe {
                    write_relation(destination, super::encoded_tables(destination),
                        selected.cast(), *root, compare_relation::<Relation>, write_value::<Relation>,
                        release_relation::<Relation>, super::writer_slice, append);
                }
                return;
            }
            unsafe {
                write_source(super::address(self), align_of::<Self>(), size_of::<ValueIdentity>(), size_of::<Vec<usize>>(), destination,
                    write_value::<ValueIdentity>, write_value::<Vec<Option<Selector>>>,
                    Origin::write_arc, write_value::<Box<Borrow>>,
                    write_value::<Vec<usize>>, write_value::<Option<Selector>>,
                    write_value::<Vec<Borrow>>, write_value::<Vec<Guard>>,
                    write_value::<Vec<Completion>>, write_value::<TaskProjection>, append);
            }
        }
        unsafe fn read(context: Slot, destination: &mut Self) -> ReadStatus {
            let (bytes, position) = unsafe { input(context) };
            let (mut out_graph, mut out_root) = (std::ptr::null(), 0usize);
            let mut decoded = std::mem::MaybeUninit::<Self>::uninit();
            let status = unsafe {
                read_source(bytes, position, context, super::decoded_tables(context),
                    decoded.as_mut_ptr().cast(), align_of::<Self>(), size_of::<ValueIdentity>(), size_of::<Vec<usize>>(),
                    &mut out_graph, &mut out_root,
                    super::read_proof::<ValueIdentity>, super::read_proof::<Vec<Option<Selector>>>,
                    Origin::read_arc, super::read_payload::<Borrow>,
                    super::read_proof::<Vec<usize>>, super::read_proof::<Option<Selector>>,
                    super::read_proof::<Vec<Borrow>>, super::read_proof::<Vec<Guard>>,
                    super::read_proof::<Vec<Completion>>, super::read_proof::<TaskProjection>,
                    build_relation::<Relation>, release_relation::<Relation>,
                    super::release_value::<Arc<Origin>>, super::release_value::<Box<Borrow>>,
                    super::release_value::<Vec<usize>>, super::release_value::<Vec<Borrow>>,
                    super::release_value::<Vec<Guard>>)
            };
            if status != ReadStatus::Success { return status; }
            if !out_graph.is_null() {
                let graph = out_graph.cast::<Relation>();
                if !unsafe { (&*graph).has_root(out_root) } { return ReadStatus::ContractBorrowSource; }
                unsafe { Arc::increment_strong_count(graph); }
                *destination = Self::Relation(unsafe { Arc::from_raw(graph) }, out_root);
            } else {
                *destination = unsafe { decoded.assume_init() };
            }
            ReadStatus::Success
        }
    }


    unsafe extern "C" {
        #[link_name = "bootstrap.condition_codec::encode_borrow_sources"]
        fn encode(tree: Address, stride: usize, path: usize, output: Slot,
            write_source: Write, append: unsafe extern "C" fn(Slot, *const u8, usize));
        #[link_name = "bootstrap.condition_codec::decode_borrow_sources"]
        fn decode(input: Bytes, position: *mut usize, context: Slot,
            output: Slot, stride: usize, condition_offset: usize, key_size: usize, scratch: Slot,
            invalid_reference: &mut u32, read_source: Read,
            compare: storage::CompareEdgeKey, drop_source: storage::DropEdgeKey) -> ReadStatus;
    }

    impl<Borrow, Origin, Relation, Guard, Completion> Native
        for storage::EdgeTree<Source<Borrow, Origin, Relation, Guard, Completion>>
    where
        Borrow: Native, Origin: PublishedOrigin, Relation: PublishedRelation, Guard: Native, Completion: Native,
        Source<Borrow, Origin, Relation, Guard, Completion>: storage::BorrowEdgeKey,
    {
        fn empty() -> Self { Self::new() }

        unsafe fn write(&self, output: Slot) {
            let group = self.group();
            let (tree, stride) = group.traversal();
            unsafe {
                encode(tree, stride, group.condition_offset(), output,
                    write_value::<Source<Borrow, Origin, Relation, Guard, Completion>>, append);
            }
        }

        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            type Compiled<B, O, R, G, C> = Source<B, O, R, G, C>;
            let (mut sources, mut invalid_reference) = (Self::new(), 0u32);
            let mut scratch = std::mem::MaybeUninit::<Compiled<Borrow, Origin, Relation, Guard, Completion>>::uninit();
            let (bytes, position) = unsafe { input(context) };
            let group = sources.group();
            let status = unsafe {
                decode(bytes, position, context, slot(&mut sources.tree), Self::STRIDE, group.condition_offset(),
                    size_of::<Compiled<Borrow, Origin, Relation, Guard, Completion>>(),
                    scratch.as_mut_ptr().cast(), &mut invalid_reference,
                    super::read_proof::<Compiled<Borrow, Origin, Relation, Guard, Completion>>,
                    <Compiled<Borrow, Origin, Relation, Guard, Completion> as BorrowEdgeKey>::COMPARE,
                    super::release_value::<Compiled<Borrow, Origin, Relation, Guard, Completion>>)
            };
            if invalid_reference != 0 {
                return unsafe { conditions::invalid_reference(context) };
            }
            if status == ReadStatus::Success { *output = sources; }
            status
        }
    }

}

#[cfg(feature = "linker")]
pub(crate) mod addresses {
    use crate::{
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
        fn union_borrows(&mut self, other: &Self);
    }

    #[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
    #[repr(C, u32)]
    pub(crate) enum Root<Storage> {
        Local { base: usize, len: usize } = 0,
        Parameter(usize) = 1,
        Resource { borrow: Storage, index: Option<Operand> } = 2,
        Buffer(usize) = 3,
        Derived(Storage) = 4,
        External(Identity<Storage>) = 5,
        Dataset { borrow: Storage, index: Option<Operand> } = 6,
    }

    #[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
    #[repr(C, u32)]
    pub(crate) enum Identity<Storage> {
        Constant(Bits) = 0,
        Value(OriginList) = 1,
        Storage(Storage) = 2,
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

    crate::codec::contracts::native_codecs!([(Storage: PublicAddressStorage)], Root<Storage>);
    crate::codec::contracts::native_codecs!([(Storage: PublicAddressStorage)], Identity<Storage>);

    unsafe extern "C" {
        #[link_name = "bootstrap.contract_borrow_codec::contract_write_address_root"]
        fn write_root(source: super::Address, storage_size: usize, output: super::Slot,
            write_storage: super::Write, write_index: super::Write, write_identity: super::Write,
            append: unsafe extern "C" fn(super::Slot, *const u8, usize));
        #[link_name = "bootstrap.contract_borrow_codec::contract_read_address_root"]
        fn read_root(input: super::Bytes, position: *mut usize, context: super::Slot, output: super::Slot,
            storage_size: usize, read_borrow: super::Read, read_index: super::Read, read_identity: super::Read,
            drop_borrow: unsafe extern "C" fn(super::Slot)) -> crate::codec::ReadStatus;
        #[link_name = "bootstrap.contract_borrow_codec::contract_write_address_identity"]
        fn write_identity(source: super::Address, output: super::Slot,
            write_ids: super::Write, write_storage: super::Write,
            append: unsafe extern "C" fn(super::Slot, *const u8, usize));
        #[link_name = "bootstrap.contract_borrow_codec::contract_read_address_identity"]
        fn read_identity(input: super::Bytes, position: *mut usize, context: super::Slot, output: super::Slot,
            read_ids: super::Read, read_borrow: super::Read) -> crate::codec::ReadStatus;
    }

    impl<Storage: PublicAddressStorage> super::Native for Root<Storage> {
        fn empty() -> Self { Self::Parameter(0) }
        unsafe fn write(&self, destination: super::Slot) {
            unsafe {
                write_root(super::address(self), size_of::<Storage>(), destination,
                    super::write_value::<Storage>, super::write_value::<Option<Operand>>,
                    super::write_value::<Identity<Storage>>, super::append);
            }
        }
        unsafe fn read(context: super::Slot, destination: &mut Self) -> crate::codec::ReadStatus {
            let (bytes, position) = unsafe { super::input(context) };
            let mut decoded = std::mem::MaybeUninit::<Self>::uninit();
            let status = unsafe {
                read_root(bytes, position, context, decoded.as_mut_ptr().cast(), size_of::<Storage>(),
                    super::read_proof::<Storage>, super::read_proof::<Option<Operand>>,
                    super::read_proof::<Identity<Storage>>, super::release_value::<Storage>)
            };
            if status == crate::codec::ReadStatus::Success {
                let value = unsafe { decoded.assume_init() };
                if matches!(value, Self::Local { .. } | Self::Buffer(_)) {
                    return unsafe { super::fail(context, "模块公开地址合同不能包含被调函数的私有存储") };
                }
                *destination = value;
            }
            status
        }
    }

    unsafe extern "C" fn write_public_storage<Storage: PublicAddressStorage>(value: super::Address, output: super::Slot) {
        unsafe { (&*value.cast::<Storage>()).public_address_storage().write(output) };
    }

    impl<Storage: PublicAddressStorage> super::Native for Identity<Storage> {
        fn empty() -> Self { Self::Constant(0) }
        unsafe fn write(&self, destination: super::Slot) {
            unsafe {
                write_identity(super::address(self), destination,
                    super::write_value::<OriginList>, write_public_storage::<Storage>, super::append);
            }
        }
        unsafe fn read(context: super::Slot, destination: &mut Self) -> crate::codec::ReadStatus {
            let (bytes, position) = unsafe { super::input(context) };
            let mut decoded = std::mem::MaybeUninit::<Self>::uninit();
            let status = unsafe {
                read_identity(bytes, position, context, decoded.as_mut_ptr().cast(),
                    super::read_proof::<OriginList>, super::read_proof::<Storage>)
            };
            if status == crate::codec::ReadStatus::Success { *destination = unsafe { decoded.assume_init() }; }
            status
        }
    }

    type OriginParts<S> = ((Root<S>, Layout, Layout), (Arc<[u32]>, bool, Arc<[bool]>));
    unsafe extern "C" {
        #[link_name = "bootstrap.contract_borrow_codec::contract_write_address_origin"]
        fn write_origin(output: super::Slot, tables: super::Slot, source: super::Address, arc_ptr: super::Address,
            write_body: super::Write, release_arc: Option<super::ReleaseRelation>,
            output_bytes: unsafe extern "C" fn(super::Slot) -> super::Bytes,
            output_truncate: unsafe extern "C" fn(super::Slot, usize),
            append: unsafe extern "C" fn(super::Slot, *const u8, usize));
        #[link_name = "bootstrap.contract_borrow_codec::contract_read_address_origin"]
        fn read_origin(input: super::Bytes, position: *mut usize, context: super::Slot, tables: super::Slot,
            read_body: unsafe extern "C" fn(super::Slot) -> super::borrow::DecodedRelation,
            release_origin: super::ReleaseRelation, out_arc: &mut super::Address) -> crate::codec::ReadStatus;
    }
    unsafe extern "C" fn write_origin_body<S: PublicAddressStorage, P>(value: super::Address, output: super::Slot) {
        let o = unsafe { &*value.cast::<Origin<S, P>>() };
        unsafe {
            super::write_triple(output,
                super::TripleFields { first: super::address(&o.root).cast_mut(), second: super::address(&o.layout).cast_mut(), third: super::address(&o.base).cast_mut() },
                super::TripleWriter { first: super::write_value::<Root<S>>, second: super::write_value::<Layout>, third: super::write_value::<Layout> });
            super::write_triple(output,
                super::TripleFields { first: super::address(&o.words).cast_mut(), second: super::address(&o.writable).cast_mut(), third: super::address(&o.initialized).cast_mut() },
                super::TripleWriter { first: super::write_value::<Arc<[u32]>>, second: super::write_value::<bool>, third: super::write_value::<Arc<[bool]>> });
        }
    }
    unsafe extern "C" fn build_origin<S: PublicAddressStorage, P: Default>(context: super::Slot) -> super::borrow::DecodedRelation {
        let mut parts = <OriginParts<S> as super::Native>::empty();
        let status = unsafe { super::read_value::<OriginParts<S>>(context, super::slot(&mut parts)) };
        if status != crate::codec::ReadStatus::Success { return super::borrow::DecodedRelation { status, graph: std::ptr::null() }; }
        let ((root, layout, base), (words, writable, initialized)) = parts;
        super::borrow::DecodedRelation { status, graph: Arc::into_raw(Arc::new(Origin { root, layout, base, words, positions: P::default(), writable, initialized })).cast() }
    }
    unsafe extern "C" fn release_origin<S, P>(ptr: super::Address) { unsafe { drop(Arc::from_raw(ptr.cast::<Origin<S, P>>())) }; }
    impl<Storage: PublicAddressStorage + Clone, Positions: Default + Clone> super::Native for Origin<Storage, Positions> {
        fn empty() -> Self {
            Self { root: super::empty(), layout: super::empty(), base: super::empty(), words: super::empty(), positions: Default::default(), writable: false, initialized: super::empty() }
        }
        unsafe fn write(&self, destination: super::Slot) {
            unsafe { write_origin(destination, super::encoded_tables(destination), super::address(self), std::ptr::null(),
                write_origin_body::<Storage, Positions>, None, super::writer_slice, super::writer_truncate, super::append) };
        }
        unsafe fn read(context: super::Slot, destination: &mut Self) -> crate::codec::ReadStatus {
            let (bytes, position) = unsafe { super::input(context) };
            let mut out_arc = std::ptr::null();
            let status = unsafe { read_origin(bytes, position, context, super::decoded_tables(context), build_origin::<Storage, Positions>, release_origin::<Storage, Positions>, &mut out_arc) };
            if status == crate::codec::ReadStatus::Success { *destination = unsafe { (&*out_arc.cast::<Self>()).clone() }; }
            status
        }
    }
    impl<Storage: PublicAddressStorage + Clone, Positions: Default + Clone> super::borrow::PublishedOrigin for Origin<Storage, Positions> {
        unsafe extern "C" fn write_arc(value: super::Address, destination: super::Slot) {
            let raw = Arc::into_raw(Arc::clone(unsafe { &*value.cast::<Arc<Self>>() })).cast();
            unsafe { write_origin(destination, super::encoded_tables(destination), raw, raw,
                write_origin_body::<Storage, Positions>, Some(release_origin::<Storage, Positions>), super::writer_slice, super::writer_truncate, super::append) };
        }
        unsafe extern "C" fn read_arc(context: super::Slot, destination: super::Slot) -> crate::codec::ReadStatus {
            let (bytes, position) = unsafe { super::input(context) };
            let mut out_arc = std::ptr::null();
            let status = unsafe { read_origin(bytes, position, context, super::decoded_tables(context), build_origin::<Storage, Positions>, release_origin::<Storage, Positions>, &mut out_arc) };
            if status == crate::codec::ReadStatus::Success {
                let ptr = out_arc.cast::<Self>();
                unsafe { Arc::increment_strong_count(ptr); destination.cast::<Arc<Self>>().write(Arc::from_raw(ptr)) };
            }
            status
        }
    }
    crate::codec::contracts::native_codecs!([(Storage: PublicAddressStorage + Clone, Positions: Default + Clone)], Origin<Storage, Positions>);
}

#[cfg(feature = "linker")]
pub(crate) mod access {
    use crate::{
        ast::Access as AccessKind,
        codec::Encode,
        compiled_facts::{Operand, conditions::Condition},
        ir::layout::AddressLayout as Layout,
    };
    use super::Native;

    #[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
    #[repr(C, u32)]
    pub(crate) enum Exclusion {
        Resource = 0,
        Ownership = 1,
        Position(AccessKind) = 2,
        View = 3,
    }
    #[derive(Clone, PartialEq, Eq)]
    #[repr(C)]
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
    #[repr(C, u32)]
    pub(crate) enum Access<Borrow, Position, Initialization, Path> {
        Resource { resources: Borrow, borrows: Borrow, kind: Exclusion, when: Path } = 0,
        Position { borrows: Borrow, when: Path, position: Position } = 1,
        Memory { borrows: Borrow, when: Path, access: AccessKind } = 2,
        Dataset { borrows: Borrow, when: Path, index: Option<Operand>, access: AccessKind, atomic: bool } = 3,
        Initialized { borrows: Borrow, initialized: Vec<Initialization>, when: Path } = 4,
        Stored { borrows: Borrow, word: u32, value: Borrow, when: Path } = 5,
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

    crate::codec::contracts::codec!(Exclusion);
    crate::codec::contracts::native_codecs!([(Borrow: Native, Proof: Native, Initialization: Native)],
        Access<Borrow, PositionAccess<Proof>, Initialization, Condition>);
    crate::codec::contracts::projected_record!(@ [Proof], PositionAccess<Proof>,
        "bootstrap.contract_value_codec::contract_write_position_access", "bootstrap.contract_value_codec::contract_read_position_access", {
            layout: Layout, written: Option<Proof>, writable: bool, initialized: bool,
        }, { external_atomic: false });

    unsafe extern "C" {
        #[link_name = "bootstrap.contract_value_codec::contract_write_exclusion"]
        fn write_exclusion(source: super::Address, output: super::Slot, append: unsafe extern "C" fn(super::Slot, *const u8, usize));
        #[link_name = "bootstrap.contract_value_codec::contract_read_exclusion"]
        fn read_exclusion(input: super::Bytes, position: *mut usize, output: super::Slot) -> crate::codec::ReadStatus;
        #[link_name = "bootstrap.contract_value_codec::contract_write_view_access"]
        fn write_access(source: super::Address, payload_offset: usize, borrow_size: usize, when_size: usize,
            vec_size: usize, index_size: usize, atomic_offset: usize, output: super::Slot,
            write_borrow: super::Write, write_kind: super::Write, write_when: super::Write,
            write_position: super::Write, write_access: super::Write, write_index: super::Write,
            write_initialized: super::Write, append: unsafe extern "C" fn(super::Slot, *const u8, usize));
        #[link_name = "bootstrap.contract_value_codec::contract_read_view_access"]
        fn read_access(input: super::Bytes, position: *mut usize, context: super::Slot, output: super::Slot,
            payload_offset: usize, borrow_size: usize, when_size: usize, vec_size: usize, index_size: usize, atomic_offset: usize,
            read_borrow: super::Read, read_kind: super::Read, read_when: super::Read,
            read_position: super::Read, read_access: super::Read, read_index: super::Read,
            read_initialized: super::Read,
            drop_borrow: unsafe extern "C" fn(super::Slot), drop_when: unsafe extern "C" fn(super::Slot),
            drop_initialized: unsafe extern "C" fn(super::Slot)) -> crate::codec::ReadStatus;
    }

    impl Native for Exclusion {
        fn empty() -> Self { Self::Resource }
        unsafe fn write(&self, destination: super::Slot) {
            unsafe { write_exclusion(super::address(self), destination, super::append) }
        }
        unsafe fn read(context: super::Slot, destination: &mut Self) -> crate::codec::ReadStatus {
            let (bytes, position) = unsafe { super::input(context) };
            unsafe { read_exclusion(bytes, position, super::slot(destination)) }
        }
    }

    impl<Borrow: Native, Proof: Native, Initialization: Native> Native for Access<Borrow, PositionAccess<Proof>, Initialization, Condition> {
        fn empty() -> Self {
            Self::Memory { borrows: Borrow::empty(), when: Condition::constant(false), access: AccessKind::Read }
        }
        unsafe fn write(&self, destination: super::Slot) {
            unsafe {
                write_access(super::address(self), align_of::<Self>(), size_of::<Borrow>(), size_of::<Condition>(),
                    size_of::<Vec<Initialization>>(), size_of::<Option<Operand>>(),
                    std::mem::offset_of!(PositionAccess<Proof>, external_atomic), destination,
                    super::write_value::<Borrow>, super::write_value::<Exclusion>, super::write_value::<Condition>,
                    super::write_value::<PositionAccess<Proof>>, super::write_value::<AccessKind>,
                    super::write_value::<Option<Operand>>, super::write_value::<Vec<Initialization>>, super::append);
            }
        }
        unsafe fn read(context: super::Slot, destination: &mut Self) -> crate::codec::ReadStatus {
            let (bytes, position) = unsafe { super::input(context) };
            let mut decoded = std::mem::MaybeUninit::<Self>::uninit();
            let status = unsafe {
                read_access(bytes, position, context, decoded.as_mut_ptr().cast(), align_of::<Self>(),
                    size_of::<Borrow>(), size_of::<Condition>(), size_of::<Vec<Initialization>>(),
                    size_of::<Option<Operand>>(), std::mem::offset_of!(PositionAccess<Proof>, external_atomic),
                    super::read_proof::<Borrow>, super::read_proof::<Exclusion>, super::read_proof::<Condition>,
                    super::read_proof::<PositionAccess<Proof>>, super::read_proof::<AccessKind>,
                    super::read_proof::<Option<Operand>>, super::read_proof::<Vec<Initialization>>,
                    super::release_value::<Borrow>, super::release_value::<Condition>,
                    super::release_value::<Vec<Initialization>>)
            };
            if status == crate::codec::ReadStatus::Success { *destination = unsafe { decoded.assume_init() }; }
            status
        }
    }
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
        #[link_name = "bootstrap.compiled_task_inputs::write_task_snapshots"]
        fn write_snapshots(source: &TaskSnapshots, output: Slot,
            write_ty: contracts::Write, write_operand: contracts::Write,
            append: unsafe extern "C" fn(Slot, *const u8, usize));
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
            unsafe {
                write_snapshots(self, output, contracts::write_value::<Ty>,
                    contracts::write_value::<SnapshotOperand>, contracts::append);
            }
        }

        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            unsafe {
                contracts::read_elements(context, &mut |(name, (ty, words)): (String, (Ty, Vec<SnapshotOperand>))| {
                    let row = SnapshotRow { name: Bytes::of(&name), ty: Arc::into_raw(Arc::new(ty)),
                        words: words.as_ptr(), count: words.len() };
                    insert_snapshot(output, row, drop_type);
                })
            }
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

    crate::codec::contracts::projected_record!(@ [(Borrow: Native, Model: Native, Proof: Native)], Guard<Borrow, Model, Proof>,
        "bootstrap.contract_value_codec::contract_write_task_guard", "bootstrap.contract_value_codec::contract_read_task_guard", {
            target: Borrow,
            ty: Ty,
            clauses: Vec<(Vec<usize>, crate::ast::OutputCondition)>,
            result: Ty,
            model: Option<Model>,
            arguments: BTreeMap<ValueIdentity, Proof>,
            returned: Vec<Reg>,
            inputs: TaskSnapshots,
        }, {});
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
        components: Borrowed,
        name: *const u8,
        name_len: usize,
        count: usize,
        kind: u32,
    }

    #[repr(C)]
    struct PublicValueRegisters {
        components: Borrowed,
        data: *const Reg,
        count: usize,
        component_count: usize,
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

    #[repr(C)]
    struct PublicProjectionHost {
        descriptions: Slot,
        component_stride: usize,
        prefix_stride: usize,
        prefix_value: usize,
        root: unsafe extern "C" fn(Slot, usize) -> Slot,
        owned_model: unsafe extern "C" fn(Slot) -> PublicModel,
        dataset_model: unsafe extern "C" fn(Slot) -> PublicModel,
        parameter: unsafe extern "C" fn(Borrowed, usize) -> PublicParameter,
        registers: unsafe extern "C" fn(Borrowed) -> PublicValueRegisters,
        value: unsafe extern "C" fn(Slot, Slot),
        dataset: unsafe extern "C" fn(Slot, Borrowed, Borrowed),
        residency: unsafe extern "C" fn(Slot, Slot),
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
        element_proof: unsafe extern "C" fn(Slot, Slot),
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.native_model::project_public_contract"]
        fn project_public_contract(
            roots: Slot, parameters: usize, count: usize, normal: Slot,
            fields: PublicContractFields, host: PublicContractHost,
        );
        #[link_name = "bootstrap.contract_codec::describe_contract_length"]
        fn describe_length(descriptions: Slot, root: &ValueIdentity, length: &ValueIdentity);
    }

    struct PublicRoots<'a, M: Model> {
        parameters: &'a [CallParameter],
        returned: &'a mut Option<ReturnedFor<M>>,
        written: &'a mut [Option<ReturnedFor<M>>],
    }

    fn slot<T>(value: &mut T) -> Slot { std::ptr::from_mut(value).cast() }

    fn component_scalars(ty: &Ty) -> Borrowed {
        ty.components.as_ptr().cast::<u8>().wrapping_add(std::mem::offset_of!((crate::ir::Scalar, u32), 0)).cast()
    }

    unsafe extern "C" fn public_root<M: Model>(roots: Slot, index: usize) -> Slot {
        let roots = unsafe { &mut *roots.cast::<PublicRoots<'_, M>>() };
        let root = if index == 0 { &mut *roots.returned } else { &mut roots.written[index - 1] };
        root.as_mut().map_or(std::ptr::null_mut(), slot)
    }

    unsafe extern "C" fn public_owned_model<M: Model>(payload: Slot) -> PublicModel {
        let value = unsafe { &mut *payload.cast::<OwnedValueFor<M>>() };
        PublicModel {
            value: slot(&mut value.value), payloads: value.payloads.as_mut_ptr().cast(),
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

    unsafe extern "C" fn public_parameter<M: Model>(roots: Borrowed, index: usize) -> PublicParameter {
        let roots = unsafe { &*roots.cast::<PublicRoots<'_, M>>() };
        match &roots.parameters[index].kind {
            CallParameterKind::Value(ty) => PublicParameter {
                components: component_scalars(ty), name: ty.name.as_ptr(), name_len: ty.name.len(),
                count: ty.components.len(), kind: if ty.dataset.is_some() { 2 } else { 1 },
            },
            CallParameterKind::Reference { .. } => PublicParameter::default(),
        }
    }

    unsafe extern "C" fn public_registers<M: Model>(value: Borrowed) -> PublicValueRegisters {
        let value = unsafe { &*value.cast::<results::Value<ProofFor<M>>>() };
        PublicValueRegisters {
            components: component_scalars(&value.ty), data: value.regs.as_ptr(),
            count: value.regs.len(), component_count: value.ty.components.len(),
        }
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

    type Slot = *mut std::ffi::c_void;
    type Borrowed = *const std::ffi::c_void;

    #[derive(Default)]
    #[repr(C)]
    struct PublicInitializationSpan {
        data: Slot,
        count: usize,
        stride: usize,
        payload: usize,
        when: usize,
    }

    impl PublicInitializationSpan {
        fn of<Origin, Borrow, Cond>(values: &mut [initialization::Fact<Origin, Borrow, Cond>]) -> Self {
            Self {
                data: values.as_mut_ptr().cast(), count: values.len(),
                stride: size_of::<initialization::Fact<Origin, Borrow, Cond>>(),
                payload: align_of::<initialization::Source<Origin, Borrow>>(),
                when: std::mem::offset_of!(initialization::Fact<Origin, Borrow, Cond>, when),
            }
        }
    }

    #[repr(C)]
    struct PublicInitializationHost {
        origin: unsafe extern "C" fn(Slot, Slot),
        borrow: unsafe extern "C" fn(Slot, Slot),
    }

    impl PublicInitializationHost {
        fn for_model<M: Model>() -> Self { Self {
            origin: normalize_origin::<M>, borrow: normalize_contract::<M::Borrow>,
        } }
    }

    unsafe extern "C" fn normalize_origin<M: Model>(normal: Slot, origin: Slot) {
        unsafe { &mut *normal.cast::<Normalizer>() }.origin(unsafe { &mut *origin.cast::<OriginFor<M>>() });
    }

    unsafe extern "C" fn normalize_contract<T: NormalizeContract>(normal: Slot, value: Slot) {
        unsafe { &mut *value.cast::<T>() }.normalize_contract(unsafe { &mut *normal.cast::<Normalizer>() });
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
        group_size: usize,
        cond_offset: usize,
        borrow_size: usize,
        next: unsafe extern "C" fn(Slot, Slot) -> u32,
        project: unsafe extern "C" fn(Slot) -> PublicAccessFields,
        proof: unsafe extern "C" fn(Slot, Slot),
        compare: unsafe extern "C" fn(Borrowed, Borrowed) -> i32,
        merge_borrow: unsafe extern "C" fn(Slot, Slot),
        drop_key: unsafe extern "C" fn(Slot),
        emit: unsafe extern "C" fn(Slot, Slot),
    }

    unsafe extern "C" fn merge_borrow<M: Model>(dst: Slot, src: Slot) {
        unsafe { addresses::PublicAddressStorage::union_borrows(&mut *dst.cast::<M::Borrow>(), &*src.cast::<M::Borrow>()) };
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.contract_ordinary_codec::group_public_access_conditions"]
        fn group_public_access_conditions(stride: usize, host: AccessGroupHost);
    }

    struct AccessGrouping<'a, M: Model> {
        input: std::collections::btree_set::IntoIter<PublicAccess<M>>,
        output: &'a mut BTreeSet<PublicAccess<M>>,
    }

    impl<M: Model> AccessGrouping<'_, M> {
        unsafe extern "C" fn next(context: Slot, destination: Slot) -> u32 {
            let state = unsafe { &mut *context.cast::<Self>() };
            let Some(access) = state.input.next() else { return 0; };
            let (key, condition) = access.replace_when(());
            unsafe { destination.cast::<AccessGroup<M>>().write(AccessGroup { key, condition }) };
            1
        }

        unsafe extern "C" fn compare(access: Borrowed, entry: Borrowed) -> i32 {
            unsafe { (&*access.cast::<AccessKey<M>>()).cmp(&(*entry.cast::<AccessGroup<M>>()).key) as i32 }
        }

        unsafe extern "C" fn emit(context: Slot, entry: Slot) {
            let state = unsafe { &mut *context.cast::<Self>() };
            let AccessGroup { key, condition } = unsafe { entry.cast::<AccessGroup<M>>().read() };
            state.output.insert(key.replace_when(condition).0);
        }
    }

    unsafe extern "C" fn public_accesses<M: Model>(normal: Slot, access: Slot) {
        let values = unsafe { &mut *access.cast::<BTreeSet<PublicAccess<M>>>() };
        let stride = const {
            assert!(align_of::<AccessGroup<M>>() <= 16);
            assert!(std::mem::offset_of!(AccessGroupRow<M>, group) == 32);
            size_of::<AccessGroupRow<M>>()
        };
        let mut grouping = AccessGrouping::<M> { input: std::mem::take(values).into_iter(), output: values };
        let host = AccessGroupHost {
            context: slot(&mut grouping), normal, initialization: PublicInitializationHost::for_model::<M>(),
            group_size: size_of::<AccessGroup<M>>(),
            cond_offset: std::mem::offset_of!(AccessGroup<M>, condition),
            borrow_size: size_of::<M::Borrow>(),
            next: AccessGrouping::<M>::next, project: access_fields::<M>, proof: normalize_proof::<M>,
            compare: AccessGrouping::<M>::compare, merge_borrow: merge_borrow::<M>,
            drop_key: super::release_value::<AccessKey<M>>, emit: AccessGrouping::<M>::emit,
        };
        unsafe { group_public_access_conditions(stride, host) };
    }

    pub(crate) fn encode_contract<M: Model>(original: &ModelContract<M>, writer: &mut crate::codec::Writer) {
        encode_projection::<M>(original, original.returned.clone(), original.written.clone(),
            original.residency.clone(), original.view_access.clone(), original.initialization.clone(),
            original.domain.clone(), writer);
    }

    pub(crate) fn canonical_bytes<M: Model>(mut contract: ModelContract<M>) -> Vec<u8> {
        let mut writer = crate::codec::Writer::default();
        let (returned, written, residency, view_access, initialized, domain) = (
            contract.returned.take(), std::mem::take(&mut contract.written), std::mem::take(&mut contract.residency),
            contract.view_access.take(), contract.initialization.take(), contract.domain.take(),
        );
        encode_projection::<M>(&contract, returned, written, residency, view_access, initialized, domain, &mut writer);
        writer.0
    }

    fn encode_projection<M: Model>(
        original: &ModelContract<M>, mut returned: Option<ReturnedFor<M>>, mut written: Vec<Option<ReturnedFor<M>>>,
        mut residency: residency::Contract<ProofFor<M>>, mut view_access: Option<BTreeSet<PublicAccess<M>>>,
        mut initialized: Option<Vec<InitializationFor<M>>>, mut domain: Option<domain::Interface<ProofFor<M>>>,
        writer: &mut crate::codec::Writer,
    ) {
        let mut normal = Normalizer::new();
        let count = written.len() + 1;
        let mut roots = PublicRoots::<M> { parameters: &original.parameters, returned: &mut returned, written: &mut written };
        let normal_slot = slot(&mut normal);
        let prefix_layout = PrefixFields::<M::Borrow>::tree_for(std::ptr::null());
        let models = PublicProjectionHost {
            descriptions: unsafe { Normalizer::descriptions(normal_slot.cast()) },
            component_stride: size_of::<(crate::ir::Scalar, u32)>(),
            prefix_stride: prefix_layout.stride, prefix_value: prefix_layout.value,
            root: public_root::<M>, owned_model: public_owned_model::<M>, dataset_model: public_dataset_model::<M>,
            parameter: public_parameter::<M>, registers: public_registers::<M>, value: public_value::<M>,
            dataset: public_dataset::<M>, residency: normalize_contract::<ResidencyFor<M>>,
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
            residency: normalize_contract::<residency::Contract<ProofFor<M>>>, accesses: public_accesses::<M>,
            element_proof: normalize_proof::<M>,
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

    #[repr(C)]
    struct ContractFields {
        parameters: Slot, result: Slot, element_inputs: Slot, returned: Slot, written: Slot,
        requires: Slot, domain: Slot, residency: Slot, view_access: Slot, initialization: Slot,
    }
    #[repr(C)]
    struct ContractWriter {
        element_inputs: super::Write, returned: super::Write, domain: super::Write,
        residency: super::Write, view_access: super::Write, initialization: super::Write,
    }
    #[repr(C)]
    struct ContractReader {
        parameters: super::Read, result: super::Read, element_inputs: super::Read, returned: super::Read,
        written: super::Read, requires: super::Read, domain: super::Read, residency: super::Read,
        view_access: super::Read, initialization: super::Read,
        reserve_inputs: unsafe extern "C" fn(Slot, usize) -> *mut Reg,
    }

    unsafe extern "C" fn reserve_inputs(output: Slot, count: usize) -> *mut Reg {
        let registers = unsafe { &mut *output.cast::<Vec<Reg>>() };
        registers.reserve_exact(count);
        registers.as_mut_ptr()
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.contract_ordinary_codec::contract_write_ordinary_contract"]
        fn write_contract(output: Slot, fields: ContractFields,
            parameters_bytes: super::Bytes, result_bytes: super::Bytes, requires_bytes: super::Bytes,
            input_values: *const Reg, input_count: usize, target: Target, frame: u8, fallible: u8,
            written_count: usize, written_stride: usize, host: ContractWriter,
            append: unsafe extern "C" fn(Slot, *const u8, usize));
        #[link_name = "bootstrap.contract_ordinary_codec::contract_read_ordinary_contract"]
        fn read_contract(context: Slot, input: super::Bytes, position: *mut usize, fields: ContractFields,
            inputs_owner: Slot, input_count: &mut usize, target: &mut Target, frame: &mut u8, fallible: &mut u8,
            host: ContractReader) -> crate::codec::ReadStatus;
    }

    impl<Returned: Native, Proof: Native + Encode + Clone, ViewAccess: Native + Ord, Initialization: Native> Contract<Returned, Proof, ViewAccess, Initialization> {
        pub(crate) unsafe fn write_public(
            output: *mut crate::codec::Writer, parameters: &Vec<CallParameter>, result: &Option<Ty>,
            inputs: &[Reg], element_inputs: &BTreeMap<ResourceInput, (usize, usize)>,
            returned: &Option<Returned>, written: &Vec<Option<Returned>>,
            requires: &BTreeSet<(ContractKind, ContractPredicate)>, target: &Target, frame: &bool, fallible: &bool,
            domain: &Option<domain::Interface<Proof>>, residency: &residency::Contract<Proof>,
            view_access: &BTreeSet<ViewAccess>, initialization: &Vec<Initialization>,
        ) {
            let (mut parameters_bytes, mut result_bytes, mut requires_bytes) =
                (crate::codec::Writer::default(), crate::codec::Writer::default(), crate::codec::Writer::default());
            super::encode(parameters, &mut parameters_bytes);
            super::encode(result, &mut result_bytes);
            super::encode(requires, &mut requires_bytes);
            unsafe {
                write_contract(output.cast(),
                    ContractFields {
                        parameters: std::ptr::null_mut(), result: std::ptr::null_mut(),
                        element_inputs: super::address(element_inputs).cast_mut(),
                        returned: super::address(returned).cast_mut(),
                        written: written.as_ptr().cast_mut().cast(), requires: std::ptr::null_mut(),
                        domain: super::address(domain).cast_mut(), residency: super::address(residency).cast_mut(),
                        view_access: super::address(view_access).cast_mut(),
                        initialization: super::address(initialization).cast_mut(),
                    },
                    super::Bytes { data: parameters_bytes.0.as_ptr(), count: parameters_bytes.0.len() },
                    super::Bytes { data: result_bytes.0.as_ptr(), count: result_bytes.0.len() },
                    super::Bytes { data: requires_bytes.0.as_ptr(), count: requires_bytes.0.len() },
                    inputs.as_ptr(), inputs.len(), *target, u8::from(*frame), u8::from(*fallible),
                    written.len(), size_of::<Option<Returned>>(),
                    ContractWriter {
                        element_inputs: super::write_value::<BTreeMap<ResourceInput, (usize, usize)>>,
                        returned: super::write_value::<Option<Returned>>,
                        domain: super::write_value::<Option<domain::Interface<Proof>>>,
                        residency: super::write_value::<residency::Contract<Proof>>,
                        view_access: super::write_value::<BTreeSet<ViewAccess>>,
                        initialization: super::write_value::<Vec<Initialization>>,
                    },
                    super::append);
            }
        }
    }

    impl<Returned: Native, Proof: Native + Encode + Clone, ViewAccess: Native + Ord, Initialization: Native> Native for Contract<Returned, Proof, ViewAccess, Initialization> {
        fn empty() -> Self {
            Self {
                parameters: Vec::new(), result: None, inputs: Vec::new(), element_inputs: BTreeMap::new(),
                returned: None, written: Vec::new(), requires: BTreeSet::new(), target: Target::empty(),
                frame: false, fallible: false, domain: None, residency: residency::Contract::default(),
                view_access: Some(BTreeSet::new()), initialization: Some(Vec::new()),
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
        unsafe fn read(context: Slot, output: &mut Self) -> crate::codec::ReadStatus {
            let mut decoded = Self::empty();
            let (mut input_count, mut target, mut frame, mut fallible) = (0usize, Target::Compute, 0u8, 0u8);
            let (input, position) = unsafe { super::input(context) };
            let status = unsafe {
                read_contract(context, input, position,
                    ContractFields {
                        parameters: slot(&mut decoded.parameters), result: slot(&mut decoded.result),
                        element_inputs: slot(&mut decoded.element_inputs), returned: slot(&mut decoded.returned),
                        written: slot(&mut decoded.written), requires: slot(&mut decoded.requires),
                        domain: slot(&mut decoded.domain), residency: slot(&mut decoded.residency),
                        view_access: slot(decoded.view_access.as_mut().unwrap()),
                        initialization: slot(decoded.initialization.as_mut().unwrap()),
                    },
                    slot(&mut decoded.inputs), &mut input_count, &mut target, &mut frame, &mut fallible,
                    ContractReader {
                        parameters: super::read_value::<Vec<CallParameter>>,
                        result: super::read_value::<Option<Ty>>,
                        element_inputs: super::read_value::<BTreeMap<ResourceInput, (usize, usize)>>,
                        returned: super::read_value::<Option<Returned>>,
                        written: super::read_value::<Vec<Option<Returned>>>,
                        requires: super::read_value::<BTreeSet<(ContractKind, ContractPredicate)>>,
                        domain: super::read_value::<Option<domain::Interface<Proof>>>,
                        residency: super::read_value::<residency::Contract<Proof>>,
                        view_access: super::read_value::<BTreeSet<ViewAccess>>,
                        initialization: super::read_value::<Vec<Initialization>>,
                        reserve_inputs,
                    })
            };
            if status == crate::codec::ReadStatus::Success {
                unsafe { decoded.inputs.set_len(input_count) };
                decoded.target = target;
                decoded.frame = frame != 0;
                decoded.fallible = fallible != 0;
                *output = decoded;
            }
            status
        }
    }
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

    #[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
    #[repr(transparent)]
    struct Borrow(EdgeTree<Source>);

    impl Default for Borrow {
        fn default() -> Self { Self(EdgeTree::new()) }
    }

    type Origin = addresses::Origin<Borrow, ()>;
    type Relation = relation::Graph<Borrow, Origin, ()>;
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

    unsafe impl CompiledSources<Source> for Borrow {}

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
        fn union_borrows(&mut self, other: &Self) {
            unsafe {
                borrow::union_borrow_edges(self.0.writable_group(), other.0.group(), std::ptr::null(),
                    borrow::BorrowEdgeMerge::new::<Source>(Source::CLONE, std::ptr::null_mut()));
            }
        }
    }

    impl relation::CompiledEpoch for () {
        fn input() -> Self {}
    }

    impl PublishedRelation for Relation {
        fn has_root(&self, root: usize) -> bool { root < self.node_count() }
    }
}

#[cfg(feature = "linker")]
pub(crate) mod relation {
    use crate::compiled_facts::{Selector, conditions::{self, Condition, RelationPath}};
    use std::{marker::PhantomData, mem::ManuallyDrop, ptr};
    use super::{Address as Borrowed, Bytes, Native, ReadStatus, Slot};

    pub(crate) trait CompiledEpoch {
        fn input() -> Self;
    }

    use super::NormalizeContract;
    use crate::compiled_facts::contract::Normalizer;

    unsafe extern "C" fn norm_seed<Borrow: NormalizeContract>(normal: Slot, seed: Slot) {
        unsafe { (&mut *seed.cast::<Borrow>()).normalize_contract(&mut *normal.cast::<Normalizer>()) };
    }

    unsafe extern "C" fn norm_edge<Origin: NormalizeContract, Epoch>(normal: Slot, edge: Slot) {
        let (normal, edge) = unsafe { (&mut *normal.cast::<Normalizer>(), &mut *edge.cast::<Edge<Origin, Epoch>>()) };
        if let Op::Position(position) = &mut edge.op {
            position.normalize_contract(normal);
        }
    }

    impl<Borrow: NormalizeContract, Origin: NormalizeContract, Epoch> NormalizeContract
        for Graph<Borrow, Origin, Epoch> {
        fn normalize_contract(&mut self, normal: &mut Normalizer) {
            unsafe {
                relation_store_normalize(
                    &mut self.store, ptr::from_mut(normal).cast(), Self::layout(),
                    norm_seed::<Borrow>, norm_edge::<Origin, Epoch>,
                );
            }
        }
    }

    #[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
    #[repr(C, u32)]
    pub(crate) enum Op<Origin, Epoch> {
        Identity = 0,
        Position(Origin) = 1,
        Read { word: u32, frame: Option<usize>, epoch: Epoch } = 2,
        Element { fields: Vec<usize>, index: Option<Selector> } = 3,
        Projection(Vec<usize>) = 4,
        Resources = 5,
        Owners = 6,
        Select(Vec<Option<Selector>>) = 7,
        Initial { origin: Origin, frame: Option<usize> } = 8,
    }

    #[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
    pub(crate) struct Edge<Origin, Epoch> {
        pub(crate) from: usize,
        pub(crate) op: Op<Origin, Epoch>,
        pub(crate) when: RelationPath,
    }

    #[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
    #[repr(C)]
    pub(crate) struct WriteField {
        pub(crate) word: u32,
        pub(crate) value: usize,
    }

    #[repr(C)]
    pub(crate) struct RelationFrame {
        pub(crate) parent: usize,
        pub(crate) writes: Slot,
        pub(crate) write_count: usize,
        pub(crate) write_cap: usize,
    }

    #[repr(C)]
    pub(crate) struct RelationNode {
        pub(crate) edges: Slot,
        pub(crate) edge_count: usize,
        pub(crate) edge_cap: usize,
        pub(crate) is_variable: u32,
        pub(crate) _pad: u32,
    }

    #[derive(Clone, Copy)]
    #[repr(C)]
    pub(crate) struct RelationInput {
        pub(crate) level: usize,
        pub(crate) index: usize,
        pub(crate) node: usize,
    }

    #[derive(Clone, Copy)]
    #[repr(C)]
    pub(crate) struct RelationStore {
        pub(crate) seeds: Slot,
        pub(crate) nodes: *mut RelationNode,
        pub(crate) node_count: usize,
        pub(crate) node_cap: usize,
        pub(crate) var_count: usize,
        pub(crate) frames: *mut RelationFrame,
        pub(crate) frame_count: usize,
        pub(crate) frame_cap: usize,
        pub(crate) inputs: *mut RelationInput,
        pub(crate) input_count: usize,
        pub(crate) input_cap: usize,
    }

    impl RelationStore {
        pub(crate) const EMPTY: Self = Self {
            seeds: ptr::null_mut(), nodes: ptr::null_mut(), node_count: 0, node_cap: 0,
            var_count: 0, frames: ptr::null_mut(), frame_count: 0, frame_cap: 0,
            inputs: ptr::null_mut(), input_count: 0, input_cap: 0,
        };
    }

    #[derive(Clone, Copy)]
    #[repr(C)]
    pub(crate) struct RelationLayout {
        pub(crate) seed_stride: usize,
        pub(crate) edge_stride: usize,
        pub(crate) edge_from: usize,
        pub(crate) edge_op: usize,
        pub(crate) edge_when: usize,
    }

    #[repr(C)]
    struct RelationCompareOps {
        seed_stride: usize,
        edge_stride: usize,
        seed: unsafe extern "C" fn(Borrowed, Borrowed) -> i32,
        edge: unsafe extern "C" fn(Borrowed, Borrowed) -> i32,
    }

    #[repr(C)]
    struct RelationWriteOps {
        layout: RelationLayout,
        write_seed: super::Write,
        write_op: super::Write,
        append: unsafe extern "C" fn(Slot, *const u8, usize),
    }

    #[repr(C)]
    struct RelationReadOps {
        layout: RelationLayout,
        init_seed: unsafe extern "C" fn(Slot),
        read_seed: super::Read,
        drop_seed: unsafe extern "C" fn(Slot),
        read_op: super::Read,
        drop_op: unsafe extern "C" fn(Slot),
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.relation_graph::relation_store_drop"]
        fn relation_store_drop(
            store: *mut RelationStore, seed_stride: usize, drop_seed: unsafe extern "C" fn(Slot),
            edge_stride: usize, drop_edge: unsafe extern "C" fn(Slot),
        );
        #[link_name = "bootstrap.relation_graph::relation_store_clone"]
        fn relation_store_clone(
            src: *const RelationStore, dst: *mut RelationStore,
            seed_stride: usize, clone_seed: unsafe extern "C" fn(Slot, Borrowed),
            edge_stride: usize, clone_edge: unsafe extern "C" fn(Slot, Borrowed),
        );
        #[link_name = "bootstrap.relation_graph::relation_store_normalize"]
        fn relation_store_normalize(
            store: *mut RelationStore, normal: Slot, layout: RelationLayout,
            norm_seed: unsafe extern "C" fn(Slot, Slot),
            norm_edge: unsafe extern "C" fn(Slot, Slot),
        );
        #[link_name = "bootstrap.relation_graph::relation_store_alloc_nodes"]
        fn relation_store_alloc_nodes(
            store: *mut RelationStore, count: usize, seed_stride: usize,
            init_seed: unsafe extern "C" fn(Slot),
        ) -> usize;
        #[link_name = "bootstrap.relation_graph::relation_store_set_variable"]
        fn relation_store_set_variable(store: *mut RelationStore, id: usize);
        #[link_name = "bootstrap.relation_graph::relation_store_insert_input"]
        fn relation_store_insert_input(store: *mut RelationStore, level: usize, index: usize, node: usize);
        #[link_name = "bootstrap.relation_graph::relation_store_find_input"]
        fn relation_store_find_input(store: *const RelationStore, level: usize, index: usize) -> usize;
        #[link_name = "bootstrap.relation_graph::relation_store_push_edge"]
        fn relation_store_push_edge(store: *mut RelationStore, node: usize, edge_stride: usize) -> Slot;
        #[link_name = "bootstrap.relation_graph::relation_store_push_frame"]
        fn relation_store_push_frame(store: *mut RelationStore, parent: usize, reserve_writes: usize) -> usize;
        #[link_name = "bootstrap.relation_graph::relation_store_pop_empty_frame"]
        fn relation_store_pop_empty_frame(store: *mut RelationStore, frame: usize) -> usize;
        #[link_name = "bootstrap.relation_graph::relation_store_push_write_fields"]
        fn relation_store_push_write_fields(
            store: *mut RelationStore, frame: usize, target: usize, has_fields: u32,
            fields: Borrowed, field_count: usize, when_false: Borrowed, when_true: Borrowed,
        );
        #[link_name = "bootstrap.relation_graph::relation_store_compare"]
        fn relation_store_compare(
            left: *const RelationStore, right: *const RelationStore, mode: u32, ops: RelationCompareOps,
        ) -> i32;
        #[link_name = "bootstrap.relation_graph::relation_store_write"]
        fn relation_store_write(store: *const RelationStore, output: Slot, ops: RelationWriteOps);
        #[link_name = "bootstrap.relation_graph::relation_store_read"]
        fn relation_store_read(
            input: Bytes, position: *mut usize, context: Slot, store: *mut RelationStore,
            invalid_variable: *mut u32, ops: RelationReadOps,
        ) -> ReadStatus;
        #[link_name = "bootstrap.compiled_relation::relation_store_validate"]
        fn relation_store_validate(
            store: *const RelationStore, seed_stride: usize, invalid_variable: u32,
            edge: unsafe extern "C" fn(Borrowed, usize) -> WalkEdge,
            release_seed: unsafe extern "C" fn(Slot),
        ) -> u32;
    }

    unsafe fn raw_slice<'a, T>(data: *const T, len: usize) -> &'a [T] {
        if len == 0 { &[] } else { unsafe { std::slice::from_raw_parts(data, len) } }
    }

    pub(crate) struct Graph<Borrow, Origin, Epoch> {
        pub(crate) store: RelationStore,
        _marker: PhantomData<(Borrow, Origin, Epoch)>,
    }

    unsafe impl<Borrow: Send, Origin: Send, Epoch: Send> Send for Graph<Borrow, Origin, Epoch> {}
    unsafe impl<Borrow: Sync, Origin: Sync, Epoch: Sync> Sync for Graph<Borrow, Origin, Epoch> {}

    impl<Borrow, Origin, Epoch> Default for Graph<Borrow, Origin, Epoch> {
        fn default() -> Self {
            Self { store: RelationStore::EMPTY, _marker: PhantomData }
        }
    }

    impl<Borrow, Origin, Epoch> Drop for Graph<Borrow, Origin, Epoch> {
        fn drop(&mut self) {
            unsafe {
                relation_store_drop(
                    &mut self.store, size_of::<Borrow>(), release_value::<Borrow>,
                    size_of::<Edge<Origin, Epoch>>(), release_value::<Edge<Origin, Epoch>>,
                );
            }
        }
    }

    pub(crate) unsafe extern "C" fn clone_value<T: Clone>(dst: Slot, src: Borrowed) {
        unsafe { dst.cast::<T>().write((*src.cast::<T>()).clone()) };
    }
    pub(crate) unsafe extern "C" fn init_default<T: Default>(slot: Slot) {
        unsafe { slot.cast::<T>().write(T::default()) };
    }
    unsafe extern "C" fn init_native<T: Native>(slot: Slot) {
        unsafe { slot.cast::<T>().write(T::empty()) };
    }
    unsafe extern "C" fn eq_value<T: PartialEq>(a: Borrowed, b: Borrowed) -> i32 {
        i32::from(unsafe { *a.cast::<T>() != *b.cast::<T>() })
    }
    unsafe extern "C" fn cmp_value<T: Ord>(a: Borrowed, b: Borrowed) -> i32 {
        unsafe { (*a.cast::<T>()).cmp(&*b.cast::<T>()) as i32 }
    }

    impl<Borrow: Clone, Origin: Clone, Epoch: Clone> Clone for Graph<Borrow, Origin, Epoch> {
        fn clone(&self) -> Self {
            let mut store = RelationStore::EMPTY;
            unsafe {
                relation_store_clone(
                    &self.store, &mut store, size_of::<Borrow>(), clone_value::<Borrow>,
                    size_of::<Edge<Origin, Epoch>>(), clone_value::<Edge<Origin, Epoch>>,
                );
            }
            Self { store, _marker: PhantomData }
        }
    }

    impl<Borrow, Origin, Epoch> Graph<Borrow, Origin, Epoch> {
        pub(crate) fn layout() -> RelationLayout {
            RelationLayout {
                seed_stride: size_of::<Borrow>(),
                edge_stride: size_of::<Edge<Origin, Epoch>>(),
                edge_from: std::mem::offset_of!(Edge<Origin, Epoch>, from),
                edge_op: std::mem::offset_of!(Edge<Origin, Epoch>, op),
                edge_when: std::mem::offset_of!(Edge<Origin, Epoch>, when),
            }
        }

        pub(crate) fn node_count(&self) -> usize { self.store.node_count }
        pub(crate) fn frame_count(&self) -> usize { self.store.frame_count }

        pub(crate) fn inputs(&self) -> &[RelationInput] {
            unsafe { raw_slice(self.store.inputs, self.store.input_count) }
        }

        pub(crate) fn insert_input(&mut self, level: usize, index: usize, node: usize) {
            unsafe { relation_store_insert_input(&mut self.store, level, index, node) };
        }

        pub(crate) fn find_input(&self, level: usize, index: usize) -> usize {
            unsafe { relation_store_find_input(&self.store, level, index) }
        }

        pub(crate) fn is_variable(&self, id: usize) -> bool {
            id < self.store.node_count && unsafe { (*self.store.nodes.add(id)).is_variable != 0 }
        }

        pub(crate) fn node_seeds(&self, id: usize) -> &Borrow {
            assert!(id < self.store.node_count);
            unsafe { &*self.store.seeds.cast::<Borrow>().add(id) }
        }

        pub(crate) fn node_seeds_mut(&mut self, id: usize) -> &mut Borrow {
            assert!(id < self.store.node_count);
            unsafe { &mut *self.store.seeds.cast::<Borrow>().add(id) }
        }

        pub(crate) fn node_edges(&self, id: usize) -> &[Edge<Origin, Epoch>] {
            let node = unsafe { &*self.store.nodes.add(id) };
            unsafe { raw_slice(node.edges.cast(), node.edge_count) }
        }

        pub(crate) fn alloc_node(&mut self) -> usize where Borrow: Default {
            unsafe { relation_store_alloc_nodes(&mut self.store, 1, size_of::<Borrow>(), init_default::<Borrow>) }
        }

        pub(crate) fn set_variable(&mut self, id: usize) {
            unsafe { relation_store_set_variable(&mut self.store, id) };
        }

        pub(crate) fn push_edge(&mut self, node: usize, edge: Edge<Origin, Epoch>) {
            let slot = unsafe { relation_store_push_edge(&mut self.store, node, size_of::<Edge<Origin, Epoch>>()) };
            unsafe { slot.cast::<Edge<Origin, Epoch>>().write(edge) };
        }

        pub(crate) fn begin_frame(&mut self, parent: Option<usize>) -> usize {
            unsafe { relation_store_push_frame(&mut self.store, parent.unwrap_or(usize::MAX), 0) }
        }

        pub(crate) fn finish_frame(&mut self, frame: usize) -> Option<usize> {
            let id = unsafe { relation_store_pop_empty_frame(&mut self.store, frame) };
            (id != usize::MAX).then_some(id)
        }

        pub(crate) fn push_write(&mut self, frame: usize, target: usize, fields: Option<&[WriteField]>, when: Condition) {
            let when = ManuallyDrop::new(when);
            let (ptr, len, has) = fields.map_or((ptr::null(), 0, 0), |s| (s.as_ptr().cast(), s.len(), 1));
            unsafe {
                relation_store_push_write_fields(
                    &mut self.store, frame, target, has, ptr, len,
                    when.cases[0].0.as_ptr().cast(), when.cases[1].0.as_ptr().cast(),
                );
            }
        }
    }

    impl<Borrow: Ord, Origin: Ord, Epoch: Ord> Graph<Borrow, Origin, Epoch> {
        fn compare_ops(ordered: bool) -> RelationCompareOps {
            RelationCompareOps {
                seed_stride: size_of::<Borrow>(),
                edge_stride: size_of::<Edge<Origin, Epoch>>(),
                seed: if ordered { cmp_value::<Borrow> } else { eq_value::<Borrow> },
                edge: if ordered { cmp_value::<Edge<Origin, Epoch>> } else { eq_value::<Edge<Origin, Epoch>> },
            }
        }

        pub(crate) fn extension(&self, other: &Self) -> bool {
            unsafe { relation_store_compare(&self.store, &other.store, 2, Self::compare_ops(false)) == 0 }
        }
    }

    impl<Borrow: Ord, Origin: Ord, Epoch: Ord> PartialEq for Graph<Borrow, Origin, Epoch> {
        fn eq(&self, other: &Self) -> bool {
            unsafe { relation_store_compare(&self.store, &other.store, 0, Self::compare_ops(false)) == 0 }
        }
    }

    impl<Borrow: Ord, Origin: Ord, Epoch: Ord> Eq for Graph<Borrow, Origin, Epoch> {}

    impl<Borrow: Ord, Origin: Ord, Epoch: Ord> PartialOrd for Graph<Borrow, Origin, Epoch> {
        fn partial_cmp(&self, other: &Self) -> Option<std::cmp::Ordering> { Some(self.cmp(other)) }
    }

    impl<Borrow: Ord, Origin: Ord, Epoch: Ord> Ord for Graph<Borrow, Origin, Epoch> {
        fn cmp(&self, other: &Self) -> std::cmp::Ordering {
            unsafe { relation_store_compare(&self.store, &other.store, 1, Self::compare_ops(true)) }.cmp(&0)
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
        #[link_name = "bootstrap.compiled_relation::release_relation_plan"]
        pub(crate) fn release_relation_plan(plan: EvaluationPlan, release: unsafe extern "C" fn(Slot));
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

    pub(crate) use super::release_value;

    crate::codec::contracts::native_codecs!([(Origin: Native, Epoch: CompiledEpoch)], Op<Origin, Epoch>);
    crate::codec::contracts::native_codecs!([(Borrow: Native, Origin: Native, Epoch: CompiledEpoch)], Graph<Borrow, Origin, Epoch>);

    unsafe extern "C" {
        #[link_name = "bootstrap.contract_borrow_codec::contract_write_relation_op"]
        fn write_op(source: Borrowed, payload_offset: usize, origin_size: usize, vec_size: usize, output: Slot,
            write_origin: super::Write, write_frame: super::Write, write_fields: super::Write,
            write_index: super::Write, write_indices: super::Write,
            append: unsafe extern "C" fn(Slot, *const u8, usize));
        #[link_name = "bootstrap.contract_borrow_codec::contract_read_relation_op"]
        fn read_op(input: super::Bytes, position: *mut usize, context: Slot, output: Slot,
            payload_offset: usize, origin_size: usize, vec_size: usize, epoch_offset: usize,
            read_frame: super::Read, read_origin: super::Read, read_fields: super::Read,
            read_index: super::Read, read_indices: super::Read, init_epoch: unsafe extern "C" fn(Slot),
            drop_origin: unsafe extern "C" fn(Slot), drop_fields: unsafe extern "C" fn(Slot)) -> crate::codec::ReadStatus;
    }

    unsafe extern "C" fn init_epoch<Epoch: CompiledEpoch>(slot: Slot) {
        unsafe { slot.cast::<Epoch>().write(Epoch::input()) };
    }

    impl<Origin: Native, Epoch: CompiledEpoch> Native for Op<Origin, Epoch> {
        fn empty() -> Self { Self::Identity }
        unsafe fn write(&self, destination: Slot) {
            unsafe {
                write_op(super::address(self), align_of::<Self>(), size_of::<Origin>(), size_of::<Vec<usize>>(), destination,
                    super::write_value::<Origin>, super::write_value::<Option<usize>>,
                    super::write_value::<Vec<usize>>, super::write_value::<Option<Selector>>,
                    super::write_value::<Vec<Option<Selector>>>, super::append);
            }
        }
        unsafe fn read(context: Slot, destination: &mut Self) -> crate::codec::ReadStatus {
            let epoch_offset = const {
                assert!(align_of::<Option<usize>>() == 8 && size_of::<Option<usize>>() == 16);
                assert!(align_of::<Epoch>() <= 8);
                align_of::<Self>() + 8 + size_of::<Option<usize>>()
            };
            let (bytes, position) = unsafe { super::input(context) };
            let mut decoded = std::mem::MaybeUninit::<Self>::uninit();
            let status = unsafe {
                read_op(bytes, position, context, decoded.as_mut_ptr().cast(),
                    align_of::<Self>(), size_of::<Origin>(), size_of::<Vec<usize>>(), epoch_offset,
                    super::read_proof::<Option<usize>>, super::read_proof::<Origin>,
                    super::read_proof::<Vec<usize>>, super::read_proof::<Option<Selector>>,
                    super::read_proof::<Vec<Option<Selector>>>, init_epoch::<Epoch>,
                    release_value::<Origin>, release_value::<Vec<usize>>)
            };
            if status == crate::codec::ReadStatus::Success { *destination = unsafe { decoded.assume_init() }; }
            status
        }
    }

    impl<Borrow: Native, Origin: Native, Epoch: CompiledEpoch> Native for Graph<Borrow, Origin, Epoch> {
        fn empty() -> Self { Self::default() }
        unsafe fn write(&self, output: Slot) {
            let ops = RelationWriteOps {
                layout: Self::layout(),
                write_seed: super::write_value::<Borrow>,
                write_op: super::write_value::<Op<Origin, Epoch>>,
                append: super::append,
            };
            unsafe { relation_store_write(&self.store, output, ops) };
        }
        unsafe fn read(context: Slot, output: &mut Self) -> crate::codec::ReadStatus {
            let (bytes, position) = unsafe { super::input(context) };
            let mut invalid_variable = 0u32;
            let ops = RelationReadOps {
                layout: Self::layout(),
                init_seed: init_native::<Borrow>,
                read_seed: super::read_value::<Borrow>,
                drop_seed: release_value::<Borrow>,
                read_op: super::read_value::<Op<Origin, Epoch>>,
                drop_op: release_value::<Op<Origin, Epoch>>,
            };
            let status = unsafe {
                relation_store_read(bytes, position, context, &mut output.store, &mut invalid_variable, ops)
            };
            if invalid_variable == 2 {
                return unsafe { conditions::invalid_reference(context) };
            }
            if status != crate::codec::ReadStatus::Success { return status; }
            let valid = unsafe {
                relation_store_validate(
                    &output.store, size_of::<Borrow>(), invalid_variable,
                    walk_edge::<Origin, Epoch>, release_value::<Borrow>,
                )
            };
            match valid {
                0 => crate::codec::ReadStatus::Success,
                1 => unsafe { super::fail(context, "invalid bound read relation") },
                _ => unsafe { super::fail(context, "cyclic read expression without an input binding") },
            }
        }
    }

}

#[cfg(feature = "linker")]
pub(crate) mod initialization {
    use super::*;

    #[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
    #[repr(C, u32)]
    pub(crate) enum Source<Origin, Borrow> {
        Position(Origin) = 0,
        Task(Borrow) = 1,
    }

    /// A normal-return guarantee names actual initialized locations.
    #[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
    #[repr(C)]
    pub(crate) struct Fact<Origin, Borrow, Condition> {
        pub source: Source<Origin, Borrow>,
        pub when: Condition,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.contract_value_codec::contract_write_initialization_source"]
        fn write_source(source: Address, output: Slot, write_origin: Write, write_borrow: Write,
            append: unsafe extern "C" fn(Slot, *const u8, usize));
        #[link_name = "bootstrap.contract_value_codec::contract_read_initialization_source"]
        fn read_source(input: Bytes, position: *mut usize, context: Slot, output: Slot,
            read_origin: Read, read_borrow: Read) -> ReadStatus;
    }

    impl<Origin: Native, Borrow: Native> Native for Source<Origin, Borrow> {
        fn empty() -> Self { Self::Task(Borrow::empty()) }

        unsafe fn write(&self, destination: Slot) {
            unsafe { write_source(address(self), destination, write_value::<Origin>, write_value::<Borrow>, append) };
        }

        unsafe fn read(context: Slot, destination: &mut Self) -> ReadStatus {
            let (bytes, position) = unsafe { input(context) };
            let mut decoded = std::mem::MaybeUninit::<Self>::uninit();
            let status = unsafe {
                read_source(bytes, position, context, decoded.as_mut_ptr().cast(),
                    read_proof::<Origin>, read_proof::<Borrow>)
            };
            if status == ReadStatus::Success { *destination = unsafe { decoded.assume_init() }; }
            status
        }
    }

    crate::codec::contracts::projected_record!(@ [(Origin: Native, Borrow: Native, Condition: Native)], Fact<Origin, Borrow, Condition>,
        "codec.value_format::contract_write_pair", "codec.value_format::contract_read_pair", {
            source: Source<Origin, Borrow>,
            when: Condition,
        }, {});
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
        "codec.value_format::contract_write_triple", "codec.value_format::contract_read_triple", {
            binding: usize,
            domain: Option<usize>,
            words: Vec<u32>,
        });

    crate::codec::contracts::projected_record!(@ [Proof], Interface<Proof>,
        "bootstrap.contract_ordinary_codec::contract_write_domain_interface", "bootstrap.contract_ordinary_codec::contract_read_domain_interface", {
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
#[repr(C, u32)]
pub(crate) enum TaskProjection {
    Returned(usize, Option<crate::compiled_facts::ValueIdentity>) = 0,
    Writes = 1,
    Places = 2,
    Initialized(Vec<Option<crate::compiled_facts::ValueIdentity>>) = 3,
}

#[cfg(feature = "linker")]
crate::codec::contracts::codec!(TaskProjection);

#[cfg(feature = "linker")]
unsafe extern "C" {
    #[link_name = "bootstrap.contract_value_codec::contract_write_task_projection"]
    fn write_task_projection(source: Address, output: Slot, write_source: Write, write_initialized: Write,
        append: unsafe extern "C" fn(Slot, *const u8, usize));
    #[link_name = "bootstrap.contract_value_codec::contract_read_task_projection"]
    fn read_task_projection(input: Bytes, position: *mut usize, context: Slot, output: Slot,
        read_source: Read, read_initialized: Read) -> ReadStatus;
}

#[cfg(feature = "linker")]
impl Native for TaskProjection {
    fn empty() -> Self { Self::Writes }
    unsafe fn write(&self, destination: Slot) {
        use crate::compiled_facts::ValueIdentity;
        unsafe {
            write_task_projection(address(self), destination,
                write_value::<Option<ValueIdentity>>, write_value::<Vec<Option<ValueIdentity>>>, append);
        }
    }
    unsafe fn read(context: Slot, destination: &mut Self) -> ReadStatus {
        use crate::compiled_facts::ValueIdentity;
        let (bytes, position) = unsafe { input(context) };
        let mut decoded = std::mem::MaybeUninit::<Self>::uninit();
        let status = unsafe {
            read_task_projection(bytes, position, context, decoded.as_mut_ptr().cast(),
                read_proof::<Option<ValueIdentity>>, read_proof::<Vec<Option<ValueIdentity>>>)
        };
        if status == ReadStatus::Success { *destination = unsafe { decoded.assume_init() }; }
        status
    }
}

#[cfg(feature = "linker")]
/// Resource paths encoded in compiled objects, shared by the producer and its linker consumer.
pub(crate) mod resources {
    use super::{self as contracts, Address, Bytes, Native, Slot};
    use crate::{codec::ReadStatus, compiled_facts::Selector};
    use std::{cmp::Ordering, fmt, marker::PhantomData, mem::{MaybeUninit, align_of, size_of}, ops::{Deref, DerefMut}, ptr};

    #[repr(C)]
    #[derive(Copy, Clone)]
    pub(crate) struct OptionalSelector {
        present: u32,
        _pad0: u32,
        _pad1: u64,
        selector: MaybeUninit<Selector>,
    }

    impl OptionalSelector {
        pub(crate) fn from_option(value: Option<Selector>) -> Self {
            match value {
                Some(selector) => Self { present: 1, _pad0: 0, _pad1: 0, selector: MaybeUninit::new(selector) },
                None => Self { present: 0, _pad0: 0, _pad1: 0, selector: MaybeUninit::zeroed() },
            }
        }
        pub(crate) fn get(&self) -> Option<Selector> {
            (self.present != 0).then(|| unsafe { self.selector.assume_init() })
        }
    }

    impl fmt::Debug for OptionalSelector {
        fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result { self.get().fmt(f) }
    }

    #[derive(Clone, Debug)]
    #[repr(C, u32)]
    pub(crate) enum Part {
        Field(usize) = 0,
        Elements = 1,
        Selected(OptionalSelector) = 2,
    }
    const _: () = assert!(size_of::<Part>() == 112 && align_of::<Part>() == 16);

    impl Part {
        pub(crate) fn selected(value: Option<Selector>) -> Self { Self::Selected(OptionalSelector::from_option(value)) }
        pub(crate) fn selector(&self) -> Option<Selector> {
            match self { Self::Selected(sel) => sel.get(), _ => None }
        }
    }
    impl PartialEq for Part { fn eq(&self, other: &Self) -> bool { self.cmp(other).is_eq() } }
    impl Eq for Part {}
    impl PartialOrd for Part { fn partial_cmp(&self, other: &Self) -> Option<Ordering> { Some(self.cmp(other)) } }
    impl Ord for Part {
        fn cmp(&self, other: &Self) -> Ordering {
            unsafe { residency_part_compare(contracts::address(self), contracts::address(other)) }.cmp(&0)
        }
    }

    #[repr(C)]
    pub(crate) struct PartRows { data: *mut Part, count: u64, capacity: u64 }
    unsafe impl Send for PartRows {}
    unsafe impl Sync for PartRows {}

    impl PartRows {
        pub(crate) const fn empty() -> Self { Self { data: ptr::null_mut(), count: 0, capacity: 0 } }
        pub(crate) fn push(&mut self, part: Part) {
            unsafe { residency_parts_push(contracts::slot(self), contracts::address(&part)) };
        }
        pub(crate) fn extend_from_slice(&mut self, parts: &[Part]) {
            unsafe { residency_parts_extend(contracts::slot(self), parts.as_ptr().cast(), parts.len() as u64) };
        }
        pub(crate) fn truncate(&mut self, len: usize) {
            unsafe { residency_parts_truncate(contracts::slot(self), len as u64) };
        }
        pub(crate) fn project_parts(parts: &[Part], mode: u32, base: usize) -> (Self, usize) {
            let mut out = Self::empty();
            let depth = unsafe {
                residency_parts_project(parts.as_ptr().cast(), parts.len() as u64, mode, base as u64, contracts::slot(&mut out))
            };
            (out, depth as usize)
        }
        pub(crate) fn depth_of(parts: &[Part]) -> usize {
            unsafe { residency_input_depth(parts.as_ptr().cast(), parts.len() as u64) as usize }
        }
    }
    impl Default for PartRows { fn default() -> Self { Self::empty() } }
    impl Drop for PartRows { fn drop(&mut self) { unsafe { residency_parts_drop(contracts::slot(self)) }; } }
    impl Clone for PartRows {
        fn clone(&self) -> Self {
            let mut out = Self::empty();
            unsafe { residency_parts_clone(contracts::address(self), contracts::slot(&mut out)) };
            out
        }
    }
    impl Deref for PartRows {
        type Target = [Part];
        fn deref(&self) -> &[Part] {
            if self.count == 0 { &[] } else { unsafe { std::slice::from_raw_parts(self.data, self.count as usize) } }
        }
    }
    impl DerefMut for PartRows {
        fn deref_mut(&mut self) -> &mut [Part] {
            if self.count == 0 { &mut [] } else { unsafe { std::slice::from_raw_parts_mut(self.data, self.count as usize) } }
        }
    }
    impl fmt::Debug for PartRows { fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result { (**self).fmt(f) } }
    impl FromIterator<Part> for PartRows {
        fn from_iter<T: IntoIterator<Item = Part>>(iter: T) -> Self {
            let mut out = Self::empty();
            for part in iter { out.push(part); }
            out
        }
    }
    impl Extend<Part> for PartRows {
        fn extend<T: IntoIterator<Item = Part>>(&mut self, iter: T) {
            for part in iter { self.push(part); }
        }
    }

    #[repr(C)]
    pub(crate) struct Input {
        pub parameter: usize,
        pub fields: PartRows,
    }
    const _: () = assert!(size_of::<Input>() == 32);

    impl Input {
        pub(crate) fn new(parameter: usize) -> Self { Self { parameter, fields: PartRows::empty() } }
        pub(crate) fn from_slice(parameter: usize, parts: &[Part]) -> Self {
            let mut fields = PartRows::empty();
            fields.extend_from_slice(parts);
            Self { parameter, fields }
        }
    }
    impl Clone for Input {
        fn clone(&self) -> Self {
            let mut out = Self::new(0);
            unsafe { residency_input_clone(contracts::address(self), contracts::slot(&mut out)) };
            out
        }
    }
    impl PartialEq for Input { fn eq(&self, other: &Self) -> bool { self.cmp(other).is_eq() } }
    impl Eq for Input {}
    impl PartialOrd for Input { fn partial_cmp(&self, other: &Self) -> Option<Ordering> { Some(self.cmp(other)) } }
    impl Ord for Input {
        fn cmp(&self, other: &Self) -> Ordering {
            unsafe { residency_input_compare(contracts::address(self), contracts::address(other)) }.cmp(&0)
        }
    }

    #[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
    #[repr(C, u32)]
    pub(crate) enum OutputKind {
        Returned = 0,
        Written(usize) = 1,
    }

    #[repr(C)]
    #[derive(Copy, Clone)]
    pub(crate) struct OrderedTree { records: Slot, root: u64, count: u64, capacity: u64 }
    impl OrderedTree {
        pub(crate) const fn empty() -> Self { Self { records: ptr::null_mut(), root: 0, count: 0, capacity: 0 } }
        pub(crate) fn is_empty(&self) -> bool { self.count == 0 }
    }
    const ORDERED_NODE_SIZE: u64 = 32;

    #[repr(C)]
    #[derive(Copy, Clone, Default)]
    struct TreeCursor { front: u64, back: u64 }

    struct OrderedIter<'a, T> { tree: *const OrderedTree, stride: u64, cursor: TreeCursor, _marker: PhantomData<&'a T> }
    impl<'a, T> OrderedIter<'a, T> {
        fn new(tree: &'a OrderedTree) -> Self {
            let stride = ORDERED_NODE_SIZE + size_of::<T>() as u64;
            let cursor = unsafe { ordered_tree_cursor(ptr::from_ref(tree).cast(), stride) };
            Self { tree: ptr::from_ref(tree), stride, cursor, _marker: PhantomData }
        }
    }
    impl<'a, T> Iterator for OrderedIter<'a, T> {
        type Item = &'a T;
        fn next(&mut self) -> Option<&'a T> {
            let entry = unsafe { ordered_tree_step(self.tree.cast(), self.stride, &mut self.cursor, 0) };
            (!entry.is_null()).then(|| unsafe { &*entry.cast::<T>() })
        }
    }

    #[repr(transparent)]
    pub(crate) struct Requirements(OrderedTree);
    unsafe impl Send for Requirements {}
    unsafe impl Sync for Requirements {}

    impl Requirements {
        pub(crate) const fn new() -> Self { Self(OrderedTree::empty()) }
    }
    impl Default for Requirements { fn default() -> Self { Self::new() } }
    impl Drop for Requirements { fn drop(&mut self) { unsafe { residency_requirements_drop(contracts::slot(&mut self.0)) }; } }
    impl Clone for Requirements {
        fn clone(&self) -> Self {
            let mut out = Self::new();
            unsafe { residency_requirements_clone(contracts::address(&self.0), contracts::slot(&mut out.0)) };
            out
        }
    }

    pub(crate) mod residency {
        use super::super::NormalizeContract;
        use super::{Input, OrderedIter, OrderedTree, OutputKind, PartRows, Requirements, read_requirements, write_requirements};
        use crate::{
            codec::{Encode, ReadStatus, contracts::{self, Address, Bytes, Native, Read, Slot, Write, read_proof, release_value}},
            compiled_facts::{ValueIdentity, contract::Normalizer, conditions::{Clause, Condition}},
        };
        use std::{cmp::Ordering, collections::BTreeMap, marker::PhantomData, mem::size_of, ptr, sync::Arc};

        #[repr(C)]
        pub(crate) struct ResidencyName { data: *mut u8, count: u64, capacity: u64 }
        unsafe impl Send for ResidencyName {}
        unsafe impl Sync for ResidencyName {}
        const _: () = assert!(size_of::<ResidencyName>() == 24);

        impl ResidencyName {
            pub(crate) const fn empty() -> Self { Self { data: ptr::null_mut(), count: 0, capacity: 0 } }
            pub(crate) fn as_bytes(&self) -> &[u8] {
                if self.count == 0 { &[] } else { unsafe { std::slice::from_raw_parts(self.data, self.count as usize) } }
            }
            pub(crate) fn as_str(&self) -> &str { unsafe { std::str::from_utf8_unchecked(self.as_bytes()) } }
        }
        impl Drop for ResidencyName { fn drop(&mut self) { unsafe { residency_name_drop(contracts::slot(self)) }; } }

        #[repr(C)]
        #[derive(Copy, Clone)]
        pub(crate) struct OutputOps {
            pub(crate) size: u64,
            pub(crate) clone: Option<unsafe extern "C" fn(Address, Slot)>,
            pub(crate) drop: Option<unsafe extern "C" fn(Slot)>,
            pub(crate) compare: Option<unsafe extern "C" fn(Address, Address) -> i32>,
            pub(crate) write: Option<unsafe extern "C" fn(Address, Slot)>,
            pub(crate) read: Option<unsafe extern "C" fn(Slot, Slot) -> ReadStatus>,
            pub(crate) normalize: Option<unsafe extern "C" fn(Slot, Slot)>,
        }

        pub(crate) type ProofMapOps = OutputOps;

        unsafe extern "C" fn clone_value<R: Clone>(src: Address, dst: Slot) {
            unsafe { dst.cast::<R>().write((&*src.cast::<R>()).clone()) };
        }
        unsafe extern "C" fn compare_value<R: Ord>(a: Address, b: Address) -> i32 {
            match unsafe { (&*a.cast::<R>()).cmp(&*b.cast::<R>()) } {
                Ordering::Less => -1, Ordering::Equal => 0, Ordering::Greater => 1,
            }
        }
        unsafe extern "C" fn compare_proof_bytes<P: Encode>(a: Address, b: Address) -> i32 {
            match unsafe { (&*a.cast::<P>()).bytes().cmp(&(&*b.cast::<P>()).bytes()) } {
                Ordering::Less => -1, Ordering::Equal => 0, Ordering::Greater => 1,
            }
        }
        unsafe extern "C" fn normalize_value<T: NormalizeContract>(normal: Slot, value: Slot) {
            unsafe { (&mut *value.cast::<T>()).normalize_contract(&mut *normal.cast::<Normalizer>()) };
        }

        pub(crate) unsafe extern "C" fn shared_args_tree<P>(slot: Address) -> Address {
            ptr::from_ref(&**unsafe { &*slot.cast::<SharedArguments<P>>() }).cast()
        }
        pub(crate) unsafe extern "C" fn wrap_shared_args<P>(src: Slot, dst: Slot) {
            unsafe { dst.cast::<SharedArguments<P>>().write(Arc::new(src.cast::<Arguments<P>>().read())) };
        }
        pub(crate) unsafe extern "C" fn clone_shared_args<P>(src: Address, dst: Slot) {
            unsafe { dst.cast::<SharedArguments<P>>().write(Arc::clone(&*src.cast::<SharedArguments<P>>())) };
        }
        pub(crate) unsafe extern "C" fn drop_shared_args<P>(slot: Slot) {
            unsafe { ptr::drop_in_place(slot.cast::<SharedArguments<P>>()) };
        }
        unsafe extern "C" fn make_mut_shared_args<P: Clone + Encode>(slot: Slot) -> Slot {
            ptr::from_mut(Arc::make_mut(unsafe { &mut *slot.cast::<SharedArguments<P>>() })).cast()
        }

        impl OutputOps {
            pub(crate) const fn for_drop<R>() -> Self {
                Self { size: size_of::<R>() as u64, clone: None, drop: Some(release_value::<R>), compare: None, write: None, read: None, normalize: None }
            }
            pub(crate) const fn for_compare<R: Ord>() -> Self {
                Self { size: size_of::<R>() as u64, clone: None, drop: Some(release_value::<R>), compare: Some(compare_value::<R>), write: None, read: None, normalize: None }
            }
            pub(crate) const fn for_analysis<R: Clone + Ord>() -> Self {
                Self { size: size_of::<R>() as u64, clone: Some(clone_value::<R>), drop: Some(release_value::<R>), compare: Some(compare_value::<R>), write: None, read: None, normalize: None }
            }
            pub(crate) const fn for_codec<R: Native + Ord>() -> Self {
                Self { size: size_of::<R>() as u64, clone: None, drop: Some(release_value::<R>), compare: Some(compare_value::<R>), write: Some(contracts::write_value::<R>), read: Some(read_proof::<R>), normalize: None }
            }
            pub(crate) const fn for_normalize<R: Ord + NormalizeContract>() -> Self {
                Self { size: size_of::<R>() as u64, clone: None, drop: Some(release_value::<R>), compare: Some(compare_value::<R>), write: None, read: None, normalize: Some(normalize_value::<R>) }
            }
            pub(crate) const fn for_clone<P: Clone>() -> Self {
                Self { size: size_of::<P>() as u64, clone: Some(clone_value::<P>), drop: Some(release_value::<P>), compare: None, write: None, read: None, normalize: None }
            }
            pub(crate) const fn for_proof_analysis<P: Clone + Encode>() -> Self {
                Self { size: size_of::<P>() as u64, clone: Some(clone_value::<P>), drop: Some(release_value::<P>), compare: Some(compare_proof_bytes::<P>), write: None, read: None, normalize: None }
            }
            pub(crate) const fn for_proof_compare<P: Encode>() -> Self {
                Self { size: size_of::<P>() as u64, clone: None, drop: Some(release_value::<P>), compare: Some(compare_proof_bytes::<P>), write: None, read: None, normalize: None }
            }
            pub(crate) const fn for_proof_codec<P: Native + Encode>() -> Self {
                Self { size: size_of::<P>() as u64, clone: None, drop: Some(release_value::<P>), compare: Some(compare_proof_bytes::<P>), write: Some(contracts::write_value::<P>), read: Some(read_proof::<P>), normalize: None }
            }
            pub(crate) const fn for_proof_normalize<P: NormalizeContract>() -> Self {
                Self { size: size_of::<P>() as u64, clone: None, drop: Some(release_value::<P>), compare: None, write: None, read: None, normalize: Some(normalize_value::<P>) }
            }
        }

        #[repr(C)]
        struct ProofMapRow<P> { key: ValueIdentity, value: *mut P }
        const _: () = assert!(size_of::<ProofMapRow<()>>() == 40);

        #[repr(transparent)]
        pub(crate) struct ProofMap<P> { tree: OrderedTree, _marker: PhantomData<P> }
        unsafe impl<P: Send> Send for ProofMap<P> {}
        unsafe impl<P: Sync> Sync for ProofMap<P> {}

        impl<P> ProofMap<P> {
            pub(crate) const fn new() -> Self { Self { tree: OrderedTree::empty(), _marker: PhantomData } }
            pub(crate) fn get(&self, id: &ValueIdentity) -> Option<&P> {
                let ptr = unsafe { proof_map_get(contracts::address(&self.tree), contracts::address(id)) };
                (!ptr.is_null()).then(|| unsafe { &*ptr.cast::<P>() })
            }
            pub(crate) fn insert(&mut self, id: ValueIdentity, value: P) {
                let value = std::mem::ManuallyDrop::new(value);
                unsafe { proof_map_insert_move(contracts::slot(&mut self.tree), contracts::address(&id), ptr::from_ref(&*value).cast(), OutputOps::for_drop::<P>()) };
            }
            pub(crate) fn iter(&self) -> impl Iterator<Item = (&ValueIdentity, &P)> {
                OrderedIter::<ProofMapRow<P>>::new(&self.tree).map(|row| (&row.key, unsafe { &*row.value }))
            }
            pub(crate) fn values(&self) -> impl Iterator<Item = &P> { self.iter().map(|(_, v)| v) }
            pub(crate) fn from_btree(map: &BTreeMap<ValueIdentity, P>) -> Self where P: Clone {
                map.iter().map(|(&id, v)| (id, v.clone())).collect()
            }
            pub(crate) fn to_btree(&self) -> BTreeMap<ValueIdentity, P> where P: Clone {
                self.iter().map(|(&id, v)| (id, v.clone())).collect()
            }
        }
        impl<P> Drop for ProofMap<P> {
            fn drop(&mut self) { unsafe { proof_map_drop(contracts::slot(&mut self.tree), release_value::<P>) }; }
        }
        impl<P: Clone> Clone for ProofMap<P> {
            fn clone(&self) -> Self {
                let mut out = Self::new();
                unsafe { proof_map_clone(contracts::address(&self.tree), contracts::slot(&mut out.tree), OutputOps::for_clone::<P>()) };
                out
            }
        }
        impl<P> FromIterator<(ValueIdentity, P)> for ProofMap<P> {
            fn from_iter<T: IntoIterator<Item = (ValueIdentity, P)>>(iter: T) -> Self {
                let mut out = Self::new();
                for (k, v) in iter { out.insert(k, v); }
                out
            }
        }
        impl<P: NormalizeContract> NormalizeContract for ProofMap<P> {
            fn normalize_contract(&mut self, normal: &mut Normalizer) {
                unsafe { proof_map_normalize(contracts::slot(normal), contracts::slot(&mut self.tree), OutputOps::for_proof_normalize::<P>()) };
            }
        }
        impl<P: Native + Encode> Native for ProofMap<P> {
            fn empty() -> Self { Self::new() }
            unsafe fn write(&self, output: Slot) {
                unsafe { proof_map_write(contracts::address(&self.tree), output, OutputOps::for_proof_codec::<P>(), contracts::append) };
            }
            unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                let (input, position) = unsafe { contracts::input(context) };
                unsafe { proof_map_read(input, position, context, contracts::slot(&mut output.tree), OutputOps::for_proof_codec::<P>()) }
            }
        }
        crate::codec::contracts::native_codecs!([(P: Native + Encode)], ProofMap<P>);

        #[repr(C)]
        struct OriginsNode { tag: u32, _pad: u32, origins: OrderedTree }
        #[repr(C)]
        struct SelectedNode<R> { tag: u32, _pad: u32, when: Condition, yes: Residency<R>, no: Residency<R> }
        #[repr(C)]
        struct OriginPayload { tag: u32, _pad: u32, input: Input, output: Slot }
        const _: () = assert!(size_of::<OriginPayload>() == 48);

        pub(crate) enum OriginView<'a, R> { Cpu, Gpu, Input(&'a Input), Output(&'a R), TaskTransfer }
        pub(crate) enum ResidencyView<'a, R> {
            Absent,
            Origins(OriginsIter<'a, R>),
            Selected(&'a Condition, &'a Residency<R>, &'a Residency<R>),
        }

        pub(crate) struct OriginsIter<'a, R> {
            inner: OrderedIter<'a, OriginPayload>,
            _marker: PhantomData<&'a R>,
        }
        impl<'a, R> Iterator for OriginsIter<'a, R> {
            type Item = OriginView<'a, R>;
            fn next(&mut self) -> Option<Self::Item> {
                let row = self.inner.next()?;
                Some(match row.tag {
                    0 => OriginView::Cpu,
                    1 => OriginView::Gpu,
                    2 => OriginView::Input(&row.input),
                    3 => OriginView::Output(unsafe { &*row.output.cast::<R>() }),
                    _ => OriginView::TaskTransfer,
                })
            }
        }

        #[repr(transparent)]
        pub(crate) struct Residency<R> { node: Slot, _marker: PhantomData<R> }
        unsafe impl<R: Send> Send for Residency<R> {}
        unsafe impl<R: Sync> Sync for Residency<R> {}

        impl<R> Residency<R> {
            pub(crate) const fn absent() -> Self { Self { node: ptr::null_mut(), _marker: PhantomData } }
            pub(crate) fn is_absent(&self) -> bool { self.node.is_null() }
            pub(crate) fn raw(&self) -> Address { self.node.cast_const() }
            pub(crate) fn raw_slot_mut(&mut self) -> &mut Slot { &mut self.node }
            pub(crate) unsafe fn from_raw(node: Slot) -> Self { Self { node, _marker: PhantomData } }
            pub(crate) fn into_raw(self) -> Slot {
                let node = self.node;
                std::mem::forget(self);
                node
            }
            pub(crate) fn cpu() -> Self { unsafe { Self::from_raw(residency_concrete(0)) } }
            pub(crate) fn gpu() -> Self { unsafe { Self::from_raw(residency_concrete(1)) } }
            pub(crate) fn task_transfer() -> Self { unsafe { Self::from_raw(residency_concrete(4)) } }
            pub(crate) fn input(input: Input) -> Self { unsafe { Self::from_raw(residency_from_input(contracts::address(&input))) } }
            pub(crate) fn output(value: R) -> Self where R: Clone + Ord {
                unsafe { Self::from_raw(residency_from_output(contracts::address(&value), OutputOps::for_analysis::<R>())) }
            }
            pub(crate) fn is_unbound(&self) -> bool { unsafe { residency_is_unbound(self.raw()) != 0 } }
            pub(crate) fn view(&self) -> ResidencyView<'_, R> {
                if self.node.is_null() { return ResidencyView::Absent; }
                match unsafe { *self.node.cast::<u32>() } {
                    1 => {
                        let node = unsafe { &*self.node.cast::<OriginsNode>() };
                        ResidencyView::Origins(OriginsIter { inner: OrderedIter::new(&node.origins), _marker: PhantomData })
                    }
                    _ => {
                        let node = unsafe { &*self.node.cast::<SelectedNode<R>>() };
                        ResidencyView::Selected(&node.when, &node.yes, &node.no)
                    }
                }
            }
        }
        impl<R> Default for Residency<R> { fn default() -> Self { unsafe { Self::from_raw(residency_unknown()) } } }
        impl<R> Drop for Residency<R> { fn drop(&mut self) { unsafe { residency_drop(self.node, release_value::<R>) }; } }
        impl<R: Clone + Ord> Clone for Residency<R> {
            fn clone(&self) -> Self {
                unsafe { Self::from_raw(residency_clone(self.raw(), size_of::<R>() as u64, clone_value::<R>, compare_value::<R>)) }
            }
        }
        impl<R: Ord> PartialEq for Residency<R> { fn eq(&self, other: &Self) -> bool { self.cmp(other).is_eq() } }
        impl<R: Ord> Eq for Residency<R> {}
        impl<R: Ord> PartialOrd for Residency<R> { fn partial_cmp(&self, other: &Self) -> Option<Ordering> { Some(self.cmp(other)) } }
        impl<R: Ord> Ord for Residency<R> {
            fn cmp(&self, other: &Self) -> Ordering {
                unsafe { residency_compare(self.raw(), other.raw(), compare_value::<R>) }.cmp(&0)
            }
        }

        #[repr(C)]
        struct ArgumentRow<P> { key: Input, value: Residency<Output<P>> }
        const _: () = assert!(size_of::<ArgumentRow<()>>() == 40);

        #[repr(transparent)]
        pub(crate) struct Arguments<P> { tree: OrderedTree, _marker: PhantomData<P> }
        unsafe impl<P: Send> Send for Arguments<P> {}
        unsafe impl<P: Sync> Sync for Arguments<P> {}

        impl<P> Arguments<P> {
            pub(crate) const fn new() -> Self { Self { tree: OrderedTree::empty(), _marker: PhantomData } }
            pub(crate) fn is_empty(&self) -> bool { self.tree.is_empty() }
            pub(crate) fn insert(&mut self, input: Input, value: Residency<Output<P>>) {
                unsafe { residency_arguments_insert(contracts::slot(&mut self.tree), contracts::address(&input), value.into_raw(), OutputOps::for_drop::<Output<P>>()) };
            }
            pub(crate) fn iter(&self) -> impl Iterator<Item = (&Input, &Residency<Output<P>>)> {
                OrderedIter::<ArgumentRow<P>>::new(&self.tree).map(|row| (&row.key, &row.value))
            }
            pub(crate) fn values(&self) -> impl Iterator<Item = &Residency<Output<P>>> { self.iter().map(|(_, value)| value) }
        }
        impl<P> Default for Arguments<P> { fn default() -> Self { Self::new() } }
        impl<P> Drop for Arguments<P> {
            fn drop(&mut self) { unsafe { residency_arguments_drop(contracts::slot(&mut self.tree), OutputOps::for_drop::<Output<P>>()) }; }
        }
        impl<P: Clone + Encode> Clone for Arguments<P> {
            fn clone(&self) -> Self {
                let mut out = Self::new();
                unsafe { residency_arguments_clone(contracts::address(&self.tree), contracts::slot(&mut out.tree), OutputOps::for_analysis::<Output<P>>()) };
                out
            }
        }
        impl<P: Encode> PartialEq for Arguments<P> { fn eq(&self, other: &Self) -> bool { self.cmp(other).is_eq() } }
        impl<P: Encode> Eq for Arguments<P> {}
        impl<P: Encode> PartialOrd for Arguments<P> { fn partial_cmp(&self, other: &Self) -> Option<Ordering> { Some(self.cmp(other)) } }
        impl<P: Encode> Ord for Arguments<P> {
            fn cmp(&self, other: &Self) -> Ordering {
                unsafe { residency_arguments_compare(contracts::address(&self.tree), contracts::address(&other.tree), OutputOps::for_compare::<Output<P>>()) }.cmp(&0)
            }
        }
        impl<P> FromIterator<(Input, Residency<Output<P>>)> for Arguments<P> {
            fn from_iter<T: IntoIterator<Item = (Input, Residency<Output<P>>)>>(iter: T) -> Self {
                let mut out = Self::new();
                for (k, v) in iter { out.insert(k, v); }
                out
            }
        }

        pub(crate) type SharedArguments<Proof> = Arc<Arguments<Proof>>;

        #[repr(C)]
        pub(crate) struct Output<Proof> {
            pub(crate) function: ResidencyName,
            pub(crate) kind: OutputKind,
            pub(crate) fields: PartRows,
            pub(crate) arguments: SharedArguments<Proof>,
            pub(crate) bindings: ProofMap<Proof>,
        }
        const _: () = assert!(size_of::<Output<()>>() == 104);

        impl<Proof: Clone> Clone for Output<Proof> {
            fn clone(&self) -> Self {
                let mut out = std::mem::MaybeUninit::<Self>::uninit();
                unsafe {
                    residency_output_clone(contracts::address(self), out.as_mut_ptr().cast(),
                        clone_shared_args::<Proof>, OutputOps::for_clone::<Proof>());
                    out.assume_init()
                }
            }
        }
        impl<Proof: Encode> PartialEq for Output<Proof> { fn eq(&self, other: &Self) -> bool { self.cmp(other).is_eq() } }
        impl<Proof: Encode> Eq for Output<Proof> {}
        impl<Proof: Encode> PartialOrd for Output<Proof> { fn partial_cmp(&self, other: &Self) -> Option<Ordering> { Some(self.cmp(other)) } }
        impl<Proof: Encode> Ord for Output<Proof> {
            fn cmp(&self, other: &Self) -> Ordering {
                unsafe {
                    residency_output_compare(contracts::address(self), contracts::address(other),
                        shared_args_tree::<Proof>, OutputOps::for_compare::<Self>(), OutputOps::for_proof_compare::<Proof>())
                }.cmp(&0)
            }
        }
        impl<Proof: Clone + Encode + NormalizeContract> NormalizeContract for Output<Proof> {
            fn normalize_contract(&mut self, normal: &mut Normalizer) {
                unsafe {
                    residency_output_normalize(contracts::slot(normal), contracts::slot(self),
                        make_mut_shared_args::<Proof>, OutputOps::for_normalize::<Self>(), OutputOps::for_proof_normalize::<Proof>());
                }
            }
        }
        impl<Proof: Native + Encode + Clone> Native for Output<Proof> {
            fn empty() -> Self {
                Self { function: ResidencyName::empty(), kind: OutputKind::Returned, fields: PartRows::empty(), arguments: SharedArguments::empty(), bindings: ProofMap::new() }
            }
            unsafe fn write(&self, output: Slot) {
                unsafe {
                    residency_output_write(contracts::address(self), output, shared_args_tree::<Proof>,
                        OutputOps::for_codec::<Self>(), OutputOps::for_proof_codec::<Proof>(), contracts::append);
                }
            }
            unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                let (input, position) = unsafe { contracts::input(context) };
                let mut invalid_reference = 0u32;
                let status = unsafe {
                    residency_output_read(input, position, context, contracts::slot(output),
                        wrap_shared_args::<Proof>, drop_shared_args::<Proof>,
                        OutputOps::for_codec::<Self>(), OutputOps::for_proof_codec::<Proof>(), &mut invalid_reference)
                };
                if invalid_reference != 0 { return unsafe { crate::compiled_facts::conditions::invalid_reference(context) }; }
                if status == ReadStatus::Success {
                    if let Err(err) = std::str::from_utf8(output.function.as_bytes()) {
                        return unsafe { crate::codec::types::reading::fail(context, err.into()) };
                    }
                }
                status
            }
        }
        crate::codec::contracts::native_codecs!([(Proof: Native + Encode + Clone)], Output<Proof>);

        #[repr(C)]
        #[derive(Clone)]
        pub(crate) struct Call<Proof> {
            pub(crate) function: String,
            pub(crate) arguments: SharedArguments<Proof>,
            pub(crate) bindings: ProofMap<Proof>,
            pub(crate) path: Clause,
        }
        const _: () = assert!(size_of::<Call<()>>() == 72);

        #[derive(Clone)]
        pub(crate) struct Contract<Proof> {
            pub(crate) required: Requirements,
            pub(crate) calls: Vec<Call<Proof>>,
        }
        impl<Proof> Default for Contract<Proof> {
            fn default() -> Self { Self { required: Requirements::new(), calls: Vec::new() } }
        }

        impl<Proof: Clone + Encode + NormalizeContract> NormalizeContract for Arguments<Proof> {
            fn normalize_contract(&mut self, normal: &mut Normalizer) {
                unsafe { residency_arguments_normalize(contracts::slot(normal), contracts::slot(&mut self.tree), OutputOps::for_normalize::<Output<Proof>>()) };
            }
        }
        impl<Proof: Clone + Encode + NormalizeContract> NormalizeContract for Residency<Output<Proof>> {
            fn normalize_contract(&mut self, normal: &mut Normalizer) {
                unsafe { residency_normalize(contracts::slot(normal), &mut self.node, OutputOps::for_normalize::<Output<Proof>>()) };
            }
        }
        impl<Proof: Clone + Encode + NormalizeContract> NormalizeContract for Contract<Proof> {
            fn normalize_contract(&mut self, normal: &mut Normalizer) {
                unsafe { super::residency_requirements_normalize(contracts::slot(normal), contracts::slot(&mut self.required.0)) };
                for call in &mut self.calls {
                    Arc::make_mut(&mut call.arguments).normalize_contract(normal);
                    call.bindings.normalize_contract(normal);
                    unsafe { normalize_clause_slot(contracts::slot(normal), contracts::slot(&mut call.path)) };
                }
            }
        }

        impl<R: Native + Ord> Native for Residency<R> {
            fn empty() -> Self { Self::absent() }
            unsafe fn write(&self, output: Slot) {
                unsafe { residency_write(self.raw(), output, OutputOps::for_codec::<R>(), contracts::append) };
            }
            unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                let (input, position) = unsafe { contracts::input(context) };
                let mut invalid_reference = 0u32;
                let status = unsafe { residency_read(input, position, context, &mut output.node, OutputOps::for_codec::<R>(), &mut invalid_reference) };
                if invalid_reference != 0 { return unsafe { crate::compiled_facts::conditions::invalid_reference(context) }; }
                status
            }
        }
        crate::codec::contracts::native_codecs!([(R: Native + Ord)], Residency<R>);

        impl<Proof: Native + Encode + Clone> Native for Arguments<Proof> {
            fn empty() -> Self { Self::new() }
            unsafe fn write(&self, output: Slot) {
                unsafe { residency_arguments_write(contracts::address(&self.tree), output, OutputOps::for_codec::<Output<Proof>>(), contracts::append) };
            }
            unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                let (input, position) = unsafe { contracts::input(context) };
                let mut invalid_reference = 0u32;
                let status = unsafe { residency_arguments_read(input, position, context, contracts::slot(&mut output.tree), OutputOps::for_codec::<Output<Proof>>(), &mut invalid_reference) };
                if invalid_reference != 0 { return unsafe { crate::compiled_facts::conditions::invalid_reference(context) }; }
                status
            }
        }
        crate::codec::contracts::native_codecs!([(Proof: Native + Encode + Clone)], Arguments<Proof>);

        crate::codec::contracts::native_codecs!([(Proof: Native + Encode + Clone)], Contract<Proof>);
        impl<Proof: Native + Encode + Clone> Native for Contract<Proof> {
            fn empty() -> Self { Self::default() }
            unsafe fn write(&self, output: Slot) {
                unsafe {
                    contracts::write_pair_with(contracts::address(&self.required), contracts::address(&self.calls), output,
                        write_requirements, contracts::write_value::<Vec<Call<Proof>>>);
                }
            }
            unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                let (mut required, mut calls) = (Requirements::new(), Vec::<Call<Proof>>::new());
                let status = unsafe {
                    contracts::read_pair(context,
                        contracts::PairFields { first: contracts::slot(&mut required), second: contracts::slot(&mut calls) },
                        contracts::PairReader { first: read_requirements, second: contracts::read_value::<Vec<Call<Proof>>> })
                };
                if status == ReadStatus::Success { *output = Self { required, calls }; }
                status
            }
        }

        crate::codec::contracts::native_codecs!([(Proof: Native + Encode + Clone)], Call<Proof>);
        impl<Proof: Native + Encode + Clone> Native for Call<Proof> {
            fn empty() -> Self {
                Self { function: String::new(), arguments: SharedArguments::<Proof>::empty(), bindings: ProofMap::new(), path: Clause::default() }
            }
            unsafe fn write(&self, output: Slot) {
                unsafe {
                    write_call(output, contracts::address(&self.function), contracts::address(&self.arguments),
                        contracts::address(&self.bindings), contracts::address(&self.path),
                        contracts::write_value::<String>, contracts::write_value::<SharedArguments<Proof>>,
                        contracts::write_value::<ProofMap<Proof>>, contracts::append);
                }
            }
            unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                let (bytes, position) = unsafe { contracts::input(context) };
                let (mut decoded, mut invalid_reference) = (Self::empty(), 0u32);
                let status = unsafe {
                    read_call(bytes, position, context, contracts::slot(&mut decoded.function),
                        contracts::slot(&mut decoded.arguments), contracts::slot(&mut decoded.bindings),
                        contracts::slot(&mut decoded.path), contracts::read_value::<String>,
                        contracts::read_value::<SharedArguments<Proof>>,
                        contracts::read_value::<ProofMap<Proof>>, &mut invalid_reference)
                };
                if invalid_reference != 0 { return unsafe { crate::compiled_facts::conditions::invalid_reference(context) }; }
                if status == ReadStatus::Success { *output = decoded; }
                status
            }
        }

        unsafe extern "C" {
            #[link_name = "bootstrap.residency_proof_map::residency_name_drop"]
            fn residency_name_drop(name: Slot);
            #[link_name = "bootstrap.residency_proof_map::proof_map_drop"]
            fn proof_map_drop(tree: Slot, drop_val: unsafe extern "C" fn(Slot));
            #[link_name = "bootstrap.residency_proof_map::proof_map_clone"]
            fn proof_map_clone(src: Address, dst: Slot, ops: ProofMapOps);
            #[link_name = "bootstrap.residency_proof_map::proof_map_get"]
            fn proof_map_get(tree: Address, key: Address) -> Address;
            #[link_name = "bootstrap.residency_proof_map::proof_map_insert_move"]
            fn proof_map_insert_move(tree: Slot, key: Address, val_src: Address, ops: ProofMapOps);
            #[link_name = "bootstrap.residency_proof_map::proof_map_normalize"]
            fn proof_map_normalize(normal: Slot, tree: Slot, ops: ProofMapOps);
            #[link_name = "bootstrap.residency_proof_map::proof_map_write"]
            fn proof_map_write(tree: Address, output: Slot, ops: ProofMapOps, append: unsafe extern "C" fn(Slot, *const u8, usize));
            #[link_name = "bootstrap.residency_proof_map::proof_map_read"]
            fn proof_map_read(input: Bytes, position: *mut usize, context: Slot, tree: Slot, ops: ProofMapOps) -> ReadStatus;
            #[link_name = "bootstrap.residency_proof_map::residency_output_clone"]
            fn residency_output_clone(src: Address, dst: Slot, clone_shared_args: unsafe extern "C" fn(Address, Slot), proof_ops: ProofMapOps);
            #[link_name = "bootstrap.residency_proof_map::residency_output_compare"]
            fn residency_output_compare(left: Address, right: Address, shared_args_tree: unsafe extern "C" fn(Address) -> Address,
                output_ops: OutputOps, proof_ops: ProofMapOps) -> i32;
            #[link_name = "bootstrap.residency_proof_map::residency_output_normalize"]
            fn residency_output_normalize(normal: Slot, out: Slot, make_mut_shared_args: unsafe extern "C" fn(Slot) -> Slot,
                output_ops: OutputOps, proof_ops: ProofMapOps);
            #[link_name = "bootstrap.residency_proof_map::residency_output_write"]
            fn residency_output_write(out: Address, output: Slot, shared_args_tree: unsafe extern "C" fn(Address) -> Address,
                output_ops: OutputOps, proof_ops: ProofMapOps, append: unsafe extern "C" fn(Slot, *const u8, usize));
            #[link_name = "bootstrap.residency_proof_map::residency_output_read"]
            fn residency_output_read(input: Bytes, position: *mut usize, context: Slot, out: Slot,
                wrap_shared_args: unsafe extern "C" fn(Slot, Slot), drop_shared_args: unsafe extern "C" fn(Slot),
                output_ops: OutputOps, proof_ops: ProofMapOps, invalid_reference: *mut u32) -> ReadStatus;
            #[link_name = "bootstrap.residency_store::residency_unknown"]
            fn residency_unknown() -> Slot;
            #[link_name = "bootstrap.residency_store::residency_concrete"]
            fn residency_concrete(tag: u32) -> Slot;
            #[link_name = "bootstrap.residency_store::residency_from_input"]
            fn residency_from_input(input: Address) -> Slot;
            #[link_name = "bootstrap.residency_store::residency_from_output"]
            fn residency_from_output(output_src: Address, ops: OutputOps) -> Slot;
            #[link_name = "bootstrap.residency_store::residency_drop"]
            fn residency_drop(root: Slot, drop_output: unsafe extern "C" fn(Slot));
            #[link_name = "bootstrap.residency_store::residency_clone"]
            fn residency_clone(root: Address, out_size: u64, clone_output: unsafe extern "C" fn(Address, Slot),
                cmp_output: unsafe extern "C" fn(Address, Address) -> i32) -> Slot;
            #[link_name = "bootstrap.residency_store::residency_compare"]
            fn residency_compare(left: Address, right: Address, cmp_output: unsafe extern "C" fn(Address, Address) -> i32) -> i32;
            #[link_name = "bootstrap.residency_store::residency_is_unbound"]
            fn residency_is_unbound(root: Address) -> u32;
            #[link_name = "bootstrap.residency_store::residency_write"]
            fn residency_write(root: Address, output: Slot, ops: OutputOps, append: unsafe extern "C" fn(Slot, *const u8, usize));
            #[link_name = "bootstrap.residency_store::residency_read"]
            fn residency_read(input: Bytes, position: *mut usize, context: Slot, output: *mut Slot, ops: OutputOps, invalid_reference: *mut u32) -> ReadStatus;
            #[link_name = "bootstrap.residency_store::residency_normalize"]
            fn residency_normalize(normal: Slot, root: *mut Slot, ops: OutputOps);
            #[link_name = "bootstrap.residency_store::residency_arguments_drop"]
            fn residency_arguments_drop(tree: Slot, ops: OutputOps);
            #[link_name = "bootstrap.residency_store::residency_arguments_clone"]
            fn residency_arguments_clone(src: Address, dst: Slot, ops: OutputOps);
            #[link_name = "bootstrap.residency_store::residency_arguments_compare"]
            fn residency_arguments_compare(left: Address, right: Address, ops: OutputOps) -> i32;
            #[link_name = "bootstrap.residency_store::residency_arguments_insert"]
            fn residency_arguments_insert(tree: Slot, input: Address, residency_owned: Slot, ops: OutputOps);
            #[link_name = "bootstrap.residency_store::residency_arguments_write"]
            fn residency_arguments_write(tree: Address, output: Slot, ops: OutputOps, append: unsafe extern "C" fn(Slot, *const u8, usize));
            #[link_name = "bootstrap.residency_store::residency_arguments_read"]
            fn residency_arguments_read(input: Bytes, position: *mut usize, context: Slot, tree: Slot, ops: OutputOps, invalid_reference: *mut u32) -> ReadStatus;
            #[link_name = "bootstrap.residency_store::residency_arguments_normalize"]
            fn residency_arguments_normalize(normal: Slot, tree: Slot, ops: OutputOps);
            #[link_name = "bootstrap.condition_contract::normalize_clause_slot"]
            fn normalize_clause_slot(normal: Slot, clause: Slot);
            #[link_name = "bootstrap.contract_ordinary_codec::contract_write_residency_call"]
            fn write_call(output: Slot, function: Address, arguments: Address, bindings: Address, path: Address,
                write_function: Write, write_arguments: Write, write_bindings: Write,
                append: unsafe extern "C" fn(Slot, *const u8, usize));
            #[link_name = "bootstrap.contract_ordinary_codec::contract_read_residency_call"]
            fn read_call(input: Bytes, position: *mut usize, context: Slot,
                function: Slot, arguments: Slot, bindings: Slot, path: Slot,
                read_function: Read, read_arguments: Read, read_bindings: Read,
                invalid_reference: &mut u32) -> ReadStatus;
        }
    }

    pub(crate) unsafe extern "C" fn write_requirements(value: Address, output: Slot) {
        unsafe { residency_requirements_write(value, output, contracts::append) };
    }

    pub(crate) unsafe extern "C" fn read_requirements(context: Slot, output: Slot) -> ReadStatus {
        let (bytes, position) = unsafe { contracts::input(context) };
        let mut invalid_reference = 0u32;
        let status = unsafe { residency_requirements_read(bytes, position, output, &mut invalid_reference) };
        if invalid_reference != 0 { return unsafe { crate::compiled_facts::conditions::invalid_reference(context) }; }
        status
    }

    crate::codec::contracts::codec!(Part);
    impl Native for Part {
        fn empty() -> Self { Self::Elements }
        unsafe fn write(&self, destination: Slot) {
            unsafe { residency_part_write(contracts::address(self), destination, contracts::append) };
        }
        unsafe fn read(context: Slot, destination: &mut Self) -> ReadStatus {
            let (bytes, position) = unsafe { contracts::input(context) };
            unsafe { residency_part_read(bytes, position, contracts::slot(destination)) }
        }
    }

    crate::codec::contracts::codec!(Input);
    impl Native for Input {
        fn empty() -> Self { Self::new(0) }
        unsafe fn write(&self, destination: Slot) {
            unsafe { residency_input_write(contracts::address(self), destination, contracts::append) };
        }
        unsafe fn read(context: Slot, destination: &mut Self) -> ReadStatus {
            let (bytes, position) = unsafe { contracts::input(context) };
            unsafe { residency_input_read(bytes, position, contracts::slot(destination)) }
        }
    }

    crate::codec::contracts::codec!(OutputKind);
    impl Native for OutputKind {
        fn empty() -> Self { Self::Returned }
        unsafe fn write(&self, destination: Slot) {
            unsafe { write_output_kind(contracts::address(self), destination, contracts::append) }
        }
        unsafe fn read(context: Slot, destination: &mut Self) -> ReadStatus {
            let (bytes, position) = unsafe { contracts::input(context) };
            unsafe { read_output_kind(bytes, position, contracts::slot(destination)) }
        }
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.ordered_tree::ordered_tree_cursor"]
        fn ordered_tree_cursor(tree: Address, stride: u64) -> TreeCursor;
        #[link_name = "bootstrap.ordered_tree::ordered_tree_step"]
        fn ordered_tree_step(tree: Address, stride: u64, cursor: &mut TreeCursor, reverse: u32) -> Slot;
        #[link_name = "bootstrap.residency_input_store::residency_part_compare"]
        fn residency_part_compare(left: Address, right: Address) -> i32;
        #[link_name = "bootstrap.residency_input_store::residency_part_write"]
        fn residency_part_write(source: Address, output: Slot, append: unsafe extern "C" fn(Slot, *const u8, usize));
        #[link_name = "bootstrap.residency_input_store::residency_part_read"]
        fn residency_part_read(input: Bytes, position: *mut usize, output: Slot) -> ReadStatus;
        #[link_name = "bootstrap.residency_input_store::residency_parts_drop"]
        fn residency_parts_drop(rows: Slot);
        #[link_name = "bootstrap.residency_input_store::residency_parts_clone"]
        fn residency_parts_clone(source: Address, output: Slot);
        #[link_name = "bootstrap.residency_input_store::residency_parts_push"]
        fn residency_parts_push(rows: Slot, part: Address);
        #[link_name = "bootstrap.residency_input_store::residency_parts_extend"]
        fn residency_parts_extend(rows: Slot, parts: Address, count: u64);
        #[link_name = "bootstrap.residency_input_store::residency_parts_truncate"]
        fn residency_parts_truncate(rows: Slot, count: u64);
        #[link_name = "bootstrap.residency_input_store::residency_parts_project"]
        fn residency_parts_project(parts: Address, count: u64, mode: u32, base: u64, output_rows: Slot) -> u64;
        #[link_name = "bootstrap.residency_input_store::residency_input_clone"]
        fn residency_input_clone(source: Address, output: Slot);
        #[link_name = "bootstrap.residency_input_store::residency_input_compare"]
        fn residency_input_compare(left: Address, right: Address) -> i32;
        #[link_name = "bootstrap.residency_input_store::residency_input_depth"]
        fn residency_input_depth(parts: Address, count: u64) -> u64;
        #[link_name = "bootstrap.residency_input_store::residency_input_write"]
        fn residency_input_write(source: Address, output: Slot, append: unsafe extern "C" fn(Slot, *const u8, usize));
        #[link_name = "bootstrap.residency_input_store::residency_input_read"]
        fn residency_input_read(input: Bytes, position: *mut usize, output: Slot) -> ReadStatus;
        #[link_name = "bootstrap.residency_requirements::residency_requirements_drop"]
        fn residency_requirements_drop(tree: Slot);
        #[link_name = "bootstrap.residency_requirements::residency_requirements_clone"]
        fn residency_requirements_clone(source: Address, output: Slot);
        #[link_name = "bootstrap.residency_requirements::residency_requirements_normalize"]
        fn residency_requirements_normalize(normal: Slot, tree: Slot);
        #[link_name = "bootstrap.residency_requirements::residency_requirements_write"]
        fn residency_requirements_write(tree: Address, output: Slot, append: unsafe extern "C" fn(Slot, *const u8, usize));
        #[link_name = "bootstrap.residency_requirements::residency_requirements_read"]
        fn residency_requirements_read(input: Bytes, position: *mut usize, tree: Slot, invalid_reference: *mut u32) -> ReadStatus;
        #[link_name = "bootstrap.contract_ordinary_codec::contract_write_residency_output_kind"]
        fn write_output_kind(source: Address, output: Slot, append: unsafe extern "C" fn(Slot, *const u8, usize));
        #[link_name = "bootstrap.contract_ordinary_codec::contract_read_residency_output_kind"]
        fn read_output_kind(input: Bytes, position: *mut usize, output: Slot) -> ReadStatus;
    }
}
