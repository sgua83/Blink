//! Typed borrows of the original proof facts held by Blink.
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
    use crate::codec::ReadStatus;
    use crate::codec::contracts::{
        self, Address, Native, Read as ReadCallback, Slot, Write as WriteCallback,
    };
    #[repr(C)]
    struct Fields {
        origins: Slot,
        conditions: Slot,
        ranges: Slot,
        nonzero: Slot,
        domains: Slot,
        views: Slot,
        addresses: Slot,
    }
    #[repr(C)]
    struct Writer {
        origins: WriteCallback,
        conditions: WriteCallback,
        ranges: WriteCallback,
        nonzero: WriteCallback,
        domains: WriteCallback,
        views: WriteCallback,
        addresses: WriteCallback,
    }
    #[repr(C)]
    struct Reader {
        origins: ReadCallback,
        conditions: ReadCallback,
        ranges: ReadCallback,
        nonzero: ReadCallback,
        domains: ReadCallback,
        views: ReadCallback,
        addresses: ReadCallback,
    }
    unsafe extern "C" {
        #[link_name = "bootstrap.contract_codec::contract_write_proof"]
        fn write(output: Slot, fields: Fields, host: Writer);
        #[link_name = "bootstrap.contract_codec::contract_read_proof"]
        fn read(context: Slot, fields: Fields, host: Reader) -> ReadStatus;
    }
    unsafe extern "C" fn write_conditions(source: Address, output: Slot) {
        unsafe { conditions::write_conditions(&*source.cast::<ConditionSlots>(), output) }
    }
    unsafe extern "C" fn read_conditions(context: Slot, output: Slot) -> ReadStatus {
        let result = unsafe { conditions::read_conditions(context) };
        unsafe {
            contracts::finish(
                context,
                result,
                &mut *output.cast::<ConditionSlots>(),
            )
        }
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
            unsafe {
                write(
                    output,
                    Fields {
                        origins: contracts::address(&self.origins).cast_mut(),
                        conditions: contracts::address(&self.conditions).cast_mut(),
                        ranges: contracts::address(&self.ranges).cast_mut(),
                        nonzero: contracts::address(&self.nonzero).cast_mut(),
                        domains: contracts::address(&self.domains).cast_mut(),
                        views: contracts::address(&self.views).cast_mut(),
                        addresses: contracts::address(&self.addresses).cast_mut(),
                    },
                    Writer {
                        origins: contracts::write_value::<OriginRows>,
                        conditions: write_conditions,
                        ranges: contracts::write_value::<ProofRanges>,
                        nonzero: contracts::write_value::<ProofNonzero>,
                        domains: contracts::write_value::<ProofDomains>,
                        views: write_views::<View>,
                        addresses: write_addresses::<Address>,
                    },
                )
            }
        }
        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            let mut origins = <OriginRows as Native>::empty();
            let mut conditions = ConditionSlots::new();
            let mut ranges = <ProofRanges as Native>::empty();
            let mut nonzero = <ProofNonzero as Native>::empty();
            let mut domains = <ProofDomains as Native>::empty();
            let mut views = <ProofColumn<View> as Native>::empty();
            let mut addresses = <ProofColumn<Option<Address>> as Native>::empty();
            let status = unsafe {
                read(
                    context,
                    Fields {
                        origins: contracts::slot(&mut origins),
                        conditions: contracts::slot(&mut conditions),
                        ranges: contracts::slot(&mut ranges),
                        nonzero: contracts::slot(&mut nonzero),
                        domains: contracts::slot(&mut domains),
                        views: contracts::slot(&mut views),
                        addresses: contracts::slot(&mut addresses),
                    },
                    Reader {
                        origins: contracts::read_value::<OriginRows>,
                        conditions: read_conditions,
                        ranges: contracts::read_value::<ProofRanges>,
                        nonzero: contracts::read_value::<ProofNonzero>,
                        domains: contracts::read_value::<ProofDomains>,
                        views: contracts::read_value::<ProofColumn<View>>,
                        addresses: contracts::read_value::<ProofColumn<Option<Address>>>,
                    },
                )
            };
            if status == ReadStatus::Success {
                *output = Self {
                    origins,
                    conditions,
                    ranges,
                    nonzero,
                    domains,
                    views,
                    addresses,
                };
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
