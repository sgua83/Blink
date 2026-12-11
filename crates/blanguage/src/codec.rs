//! 模块产物的接口编码。该字节合同随实际定义／引用交给对象与链接器。
use std::{collections::{BTreeMap, BTreeSet}, ffi::c_void};
#[cfg(feature = "linker")]
use contracts::{DecodedRelations, EncodedRelations};
pub(crate) type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;

#[repr(C)]
#[derive(Default)]
pub(crate) struct ArtifactBytes { data: *mut u8, length: usize }

#[repr(C)]
#[derive(Default)]
pub(crate) struct ArtifactBuffer { bytes: ArtifactBytes, capacity: usize, failed: u32 }

unsafe extern "C" {
    #[link_name = "bootstrap.artifact_buffer::append_encoded"]
    fn append_artifact_bytes(output: *mut c_void, bytes: *const u8, count: usize);
    #[link_name = "bootstrap.artifact_buffer::completed_artifact_length"]
    fn completed_artifact_length(buffer: &ArtifactBuffer) -> usize;
    #[link_name = "bootstrap.artifact_buffer::release_artifact_bytes"]
    fn release_artifact_bytes(data: *mut u8);
}

impl ArtifactBuffer {
    pub(crate) fn sink(&mut self) -> ArtifactSink {
        ArtifactSink::borrowed(std::ptr::from_mut(self).cast(), append_artifact_bytes)
    }

    pub(crate) fn into_text(self) -> String {
        unsafe { completed_artifact_length(&self); }
        self.bytes.text()
    }
}

impl ArtifactBytes {
    pub(crate) fn text(&self) -> String {
        if self.length == 0 { return String::new(); }
        // Blink publishes only UTF-8 text here. Copy it into the SDK's String result.
        unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(self.data, self.length)) }.to_owned()
    }
}

impl Drop for ArtifactBytes {
    fn drop(&mut self) {
        unsafe { release_artifact_bytes(self.data); }
    }
}

unsafe extern "C" {
    #[link_name = "blink.text_core::append_json_string"]
    fn append_json_string(
        input: *const u8,
        count: usize,
        output: *mut c_void,
        emit: unsafe extern "C" fn(*mut c_void, *const u8, usize),
    );
}

#[derive(Clone, Copy)]
#[repr(C)]
pub struct ArtifactSink {
    context: *mut c_void,
    append: unsafe extern "C" fn(*mut c_void, *const u8, usize),
}

impl ArtifactSink {
    pub(crate) fn borrowed(context: *mut c_void, append: unsafe extern "C" fn(*mut c_void, *const u8, usize)) -> Self {
        Self { context, append }
    }

    pub(crate) fn context(&self) -> *mut c_void { self.context }

    pub(crate) fn append(&self, value: &str) {
        unsafe { (self.append)(self.context, value.as_ptr(), value.len()); }
    }

    pub(crate) fn quoted(&self, value: &str) {
        unsafe { append_json_string(value.as_ptr(), value.len(), self.context, self.append); }
    }

    #[cfg(feature = "compiler")]
    pub(crate) fn hex(&self, data: &[u8]) {
        #[repr(C)]
        struct Bytes { data: *const u8, length: usize }
        unsafe extern "C" {
            #[link_name = "bootstrap.artifact_encoding::json_hex"]
            fn write_hexadecimal(sink: ArtifactSink, bytes: Bytes);
        }
        unsafe { write_hexadecimal(*self, Bytes { data: data.as_ptr(), length: data.len() }); }
    }
}

impl std::fmt::Write for ArtifactSink {
    fn write_str(&mut self, value: &str) -> std::fmt::Result {
        self.append(value);
        Ok(())
    }
}

#[derive(Default)]
pub(crate) struct Writer(
    pub Vec<u8>,
    #[cfg(feature = "linker")]
    EncodedRelations,
);

impl Writer {
    pub(crate) fn new(bytes: Vec<u8>) -> Self {
        Self(
            bytes,
            #[cfg(feature = "linker")]
            EncodedRelations::default(),
        )
    }

    pub(crate) fn clear(&mut self) {
        self.0.clear();
        #[cfg(feature = "linker")]
        self.1.clear();
    }
}

pub(crate) struct Reader<'a> {
    bytes: &'a [u8],
    position: usize,
    #[cfg(feature = "linker")]
    relations: DecodedRelations,
}
impl<'a> Reader<'a> {
    pub fn new(bytes: &'a [u8]) -> Self {
        Self {
            bytes,
            position: 0,
            #[cfg(feature = "linker")]
            relations: DecodedRelations::default(),
        }
    }
    fn take(&mut self, size: usize) -> Result<&'a [u8]> {
        let end = self.position.checked_add(size).ok_or("模块接口长度溢出")?;
        let bytes = self.bytes.get(self.position..end).ok_or("模块接口被截断")?;
        self.position = end;
        Ok(bytes)
    }
    pub(crate) fn with_native_input<T>(&mut self,read:impl FnOnce(&[u8],&mut usize)->Result<T>)->Result<T>{
        read(self.bytes,&mut self.position)
    }
    pub fn text(&mut self) -> Result<&'a str> {
        let size = usize::decode(self)?;
        Ok(std::str::from_utf8(self.take(size)?)?)
    }
    pub fn finish(self) -> Result<()> {
        if self.position != self.bytes.len() {
            return Err("模块接口有未消费内容".into());
        }
        Ok(())
    }
}
pub(crate) trait Encode {
    fn encode(&self, writer: &mut Writer);
    fn bytes(&self) -> Vec<u8> {
        let mut writer = Writer::default();
        self.encode(&mut writer);
        writer.0
    }
}
impl<T: Encode + ?Sized> Encode for &T {
    fn encode(&self, writer: &mut Writer) { T::encode(*self, writer); }
}
pub(crate) trait Decode: Sized {
    fn decode(reader: &mut Reader<'_>) -> Result<Self>;
    fn from_bytes(bytes: &[u8]) -> Result<Self> {
        let mut reader = Reader::new(bytes);
        let value = Self::decode(&mut reader)?;
        reader.finish()?;
        Ok(value)
    }
}
macro_rules! integer{($($ty:ty),*)=>{$(impl Encode for $ty{fn encode(&self,w:&mut Writer){w.0.extend(self.to_le_bytes());}}impl Decode for $ty{fn decode(r:&mut Reader<'_>)->Result<Self>{Ok(Self::from_le_bytes(r.take(size_of::<Self>())?.try_into()?))}})*};}
integer!(u8, u16, u32, u64);
impl Encode for usize {
    fn encode(&self, w: &mut Writer) {
        (*self as u64).encode(w);
    }
}
impl Decode for usize {
    fn decode(r: &mut Reader<'_>) -> Result<Self> {
        Ok(Self::try_from(u64::decode(r)?)?)
    }
}
impl Encode for bool {
    fn encode(&self, w: &mut Writer) {
        u8::from(*self).encode(w);
    }
}
impl Decode for bool {
    fn decode(r: &mut Reader<'_>) -> Result<Self> {
        match u8::decode(r)? {
            0 => Ok(false),
            1 => Ok(true),
            _ => Err("模块布尔值编码错误".into()),
        }
    }
}
impl<T: Encode> Encode for [T] {
    fn encode(&self, w: &mut Writer) {
        self.len().encode(w);
        for value in self {
            value.encode(w);
        }
    }
}
impl<T: Encode> Encode for Vec<T> {
    fn encode(&self, w: &mut Writer) {
        self.as_slice().encode(w);
    }
}
impl<T: Decode> Decode for Vec<T> {
    fn decode(r: &mut Reader<'_>) -> Result<Self> {
        (0..usize::decode(r)?).map(|_| T::decode(r)).collect()
    }
}
impl Encode for String {
    fn encode(&self, w: &mut Writer) {
        self.len().encode(w);
        w.0.extend(self.as_bytes());
    }
}
impl Decode for String {
    fn decode(r: &mut Reader<'_>) -> Result<Self> {
        Ok(r.text()?.to_owned())
    }
}
impl<T: Encode> Encode for Option<T> {
    fn encode(&self, w: &mut Writer) {
        self.is_some().encode(w);
        if let Some(value) = self {
            value.encode(w);
        }
    }
}
impl<T: Decode> Decode for Option<T> {
    fn decode(r: &mut Reader<'_>) -> Result<Self> {
        Ok(if bool::decode(r)? {
            Some(T::decode(r)?)
        } else {
            None
        })
    }
}
impl<T: Encode> Encode for Box<T> {
    fn encode(&self, w: &mut Writer) {
        (**self).encode(w);
    }
}
impl<T: Decode> Decode for Box<T> {
    fn decode(r: &mut Reader<'_>) -> Result<Self> {
        Ok(Box::new(T::decode(r)?))
    }
}
impl<T: Encode> Encode for std::sync::Arc<T> {
    fn encode(&self,w:&mut Writer) { (**self).encode(w); }
}
impl<T: Decode> Decode for std::sync::Arc<T> {
    fn decode(r:&mut Reader<'_>)->Result<Self> { Ok(std::sync::Arc::new(T::decode(r)?)) }
}
impl<T: Encode + Ord> Encode for BTreeSet<T> {
    fn encode(&self, w: &mut Writer) {
        self.len().encode(w);
        for value in self {
            value.encode(w);
        }
    }
}
impl<T: Decode + Ord> Decode for BTreeSet<T> {
    fn decode(r: &mut Reader<'_>) -> Result<Self> {
        (0..usize::decode(r)?).map(|_| T::decode(r)).collect()
    }
}
impl<K: Encode + Ord, V: Encode> Encode for BTreeMap<K, V> {
    fn encode(&self, w: &mut Writer) {
        self.len().encode(w);
        for (key, value) in self {
            key.encode(w);
            value.encode(w);
        }
    }
}
impl<K: Decode + Ord, V: Decode> Decode for BTreeMap<K, V> {
    fn decode(r: &mut Reader<'_>) -> Result<Self> {
        (0..usize::decode(r)?)
            .map(|_| Ok((K::decode(r)?, V::decode(r)?)))
            .collect()
    }
}
impl<const N: usize> Encode for [u8; N] {
    fn encode(&self, w: &mut Writer) {
        w.0.extend_from_slice(self);
    }
}
impl<const N: usize> Decode for [u8; N] {
    fn decode(r: &mut Reader<'_>) -> Result<Self> {
        Ok(r.take(N)?.try_into()?)
    }
}
macro_rules! tuple{($($ty:ident:$index:tt),*)=>{impl<$($ty:Encode),*> Encode for ($($ty,)*){fn encode(&self,w:&mut Writer){$(self.$index.encode(w);)*}}impl<$($ty:Decode),*> Decode for ($($ty,)*){fn decode(r:&mut Reader<'_>)->Result<Self>{Ok(($($ty::decode(r)?,)*))}}};}
tuple!(A:0,B:1);
tuple!(A:0,B:1,C:2);
macro_rules! record{
    ($(@<$($generic:ident),+>)? $ty:ty{$($field:ident),*$(,)?})=>{
        impl$(<$($generic: $crate::codec::Encode),+>)? $crate::codec::Encode for $ty{fn encode(&self,w:&mut $crate::codec::Writer){$($crate::codec::Encode::encode(&self.$field,w);)*}}
        impl$(<$($generic: $crate::codec::Decode),+>)? $crate::codec::Decode for $ty{fn decode(r:&mut $crate::codec::Reader<'_>)->$crate::codec::Result<Self>{Ok(Self{$($field:$crate::codec::Decode::decode(r)?,)*})}}
    };
}
macro_rules! variants{
    ($(@<$($generic:ident),+>)? $ty:ty{$($tag:literal=>$variant:ident$(($($binding:ident),*))?$({$($field:ident),*})?),*$(,)?})=>{
        impl$(<$($generic: $crate::codec::Encode),+>)? $crate::codec::Encode for $ty{fn encode(&self,w:&mut $crate::codec::Writer){match self{$(Self::$variant$(($($binding),*))?$({$($field),*})?=>{$crate::codec::Encode::encode(&($tag as u32),w);$($($crate::codec::Encode::encode($binding,w);)*)?$($($crate::codec::Encode::encode($field,w);)*)?}),*}}}
        impl$(<$($generic: $crate::codec::Decode),+>)? $crate::codec::Decode for $ty{fn decode(r:&mut $crate::codec::Reader<'_>)->$crate::codec::Result<Self>{Ok(match <u32 as $crate::codec::Decode>::decode(r)?{$($tag=>Self::$variant$(( $( {let $binding=$crate::codec::Decode::decode(r)?;$binding} ),* ))?$({$($field:$crate::codec::Decode::decode(r)?),*})?),*,_=>return Err(concat!("模块枚举编码错误：",stringify!($ty)).into())})}}
    };
}
use crate::{ast, ir};
pub(crate) use {record, variants};
pub(crate) mod types;
impl Encode for ir::Ty {
    fn encode(&self,writer:&mut Writer) { types::encode(self,writer); }
}
impl Decode for ir::Ty {
    fn decode(reader:&mut Reader<'_>)->Result<Self> {
        types::reading::decode(reader)
    }
}

record!(ast::Span { start, end });

pub(crate) use types::reading::ReadStatus;
#[cfg(feature = "compiler")]
pub(crate) use types::reading::{ConditionFields, ConditionTag, IntervalSlots, PredicateFields, PredicateTag,
    append_interval, condition_fields, predicate_fields};

pub(crate) mod contracts;

// Physical construction for the original public contract wire.
crate::codec::contracts::projected_record!(ir::Buffer, "codec.value_format::contract_write_buffer", "codec.value_format::contract_read_buffer", {
    name: String,
    access: ast::Access,
    ty: ir::Ty,
    stride: u32,
    count: ir::OptionalValue<u32>,
});

crate::codec::contracts::codec!(ir::Uniform);

const _: () = {
    use crate::codec::ReadStatus;
    use crate::codec::contracts::{
        self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
    };
    #[repr(C)]
    struct Fields {
        name: Slot,
        ty: Slot,
        offset: Slot,
        ranges: Slot,
    }
    #[repr(C)]
    struct Writer {
        name: WriteCallback,
        ty: WriteCallback,
        offset: WriteCallback,
        ranges: WriteCallback,
    }
    #[repr(C)]
    struct Reader {
        name: ReadCallback,
        ty: ReadCallback,
        offset: ReadCallback,
        ranges: ReadCallback,
    }
    unsafe extern "C" {
        #[link_name = "codec.value_format::contract_write_uniform"]
        fn write(output: Slot, fields: Fields, host: Writer, constrained: u32,
            append: unsafe extern "C" fn(Slot, *const u8, usize));
        #[link_name = "codec.value_format::contract_read_uniform"]
        fn read(input: contracts::Bytes, position: *mut usize, context: Slot, fields: Fields, host: Reader) -> ReadStatus;
    }
    type Ranges = ir::OriginList<(usize, ir::OriginList<ir::BitRange>)>;

    impl Native for ir::Uniform {
        fn empty() -> Self {
            Self {
                name: <String as Native>::empty(),
                ty: <ir::Ty as Native>::empty(),
                offset: <u32 as Native>::empty(),
                ranges: ir::OriginList::default(),
            }
        }
        unsafe fn write(&self, output: Slot) {
            unsafe {
                write(
                    output,
                    Fields {
                        name: contracts::address(&self.name).cast_mut(),
                        ty: contracts::address(&self.ty).cast_mut(),
                        offset: contracts::address(&self.offset).cast_mut(),
                        ranges: contracts::address(&self.ranges).cast_mut(),
                    },
                    Writer {
                        name: contracts::write_value::<String>,
                        ty: contracts::write_value::<ir::Ty>,
                        offset: contracts::write_value::<u32>,
                        ranges: contracts::write_value::<Ranges>,
                    },
                    u32::from(!self.ranges.is_empty()),
                    contracts::append,
                )
            }
        }
        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            output.ranges.clear();
            let (input, position) = unsafe { contracts::input(context) };
            unsafe {
                read(
                    input,
                    position,
                    context,
                    Fields {
                        name: contracts::slot(&mut output.name),
                        ty: contracts::slot(&mut output.ty),
                        offset: contracts::slot(&mut output.offset),
                        ranges: contracts::slot(&mut output.ranges),
                    },
                    Reader {
                        name: contracts::read_value::<String>,
                        ty: contracts::read_value::<ir::Ty>,
                        offset: contracts::read_value::<u32>,
                        ranges: contracts::read_value::<Ranges>,
                    },
                )
            }
        }
    }
};

const _: () = {
    use crate::codec::ReadStatus;
    use crate::codec::contracts::{self, Native, Slot};
    unsafe extern "C" {
        #[link_name = "codec.resource_pod_wire::pod_write_u32_word"]
        fn write_word(value: u32, output: Slot, append: unsafe extern "C" fn(Slot, *const u8, usize));
        #[link_name = "codec.resource_pod_wire::pod_read_access"]
        fn read_access(input: contracts::Bytes, position: *mut usize, output: &mut ast::Access) -> ReadStatus;
        #[link_name = "codec.resource_pod_wire::pod_read_target"]
        fn read_target(input: contracts::Bytes, position: *mut usize, output: &mut ast::Target) -> ReadStatus;
        #[link_name = "codec.resource_pod_wire::pod_read_call_parameter_kind_tag"]
        fn read_param_tag(input: contracts::Bytes, position: *mut usize, output: &mut u32) -> ReadStatus;
        #[link_name = "codec.resource_pod_wire::pod_read_contract_kind"]
        fn read_contract_kind(input: contracts::Bytes, position: *mut usize, output: &mut ast::ContractKind) -> ReadStatus;
        #[link_name = "codec.resource_pod_wire::pod_write_scalar"]
        fn write_scalar(value: u8, output: Slot, append: unsafe extern "C" fn(Slot, *const u8, usize));
        #[link_name = "codec.resource_pod_wire::pod_read_scalar"]
        fn read_scalar(input: contracts::Bytes, position: *mut usize, output: &mut ir::Scalar) -> ReadStatus;
    }
    impl Native for ast::Access {
        fn empty() -> Self { Self::Value }
        unsafe fn write(&self, output: Slot) { unsafe { write_word(*self as u32, output, contracts::append) } }
        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            let (bytes, position) = unsafe { contracts::input(context) };
            unsafe { read_access(bytes, position, output) }
        }
    }
    contracts::codec!(ast::Access);

    impl Native for ast::Target {
        fn empty() -> Self { Self::Compute }
        unsafe fn write(&self, output: Slot) { unsafe { write_word(*self as u32, output, contracts::append) } }
        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            let (bytes, position) = unsafe { contracts::input(context) };
            unsafe { read_target(bytes, position, output) }
        }
    }
    contracts::codec!(ast::Target);

    impl Native for ir::CallParameterKind {
        fn empty() -> Self { Self::Value(contracts::empty()) }
        unsafe fn write(&self, output: Slot) {
            match self {
                Self::Value(ty) => unsafe { write_word(0, output, contracts::append); ty.write(output) },
                Self::Reference { ty, access } => unsafe {
                    write_word(1, output, contracts::append);
                    ty.write(output);
                    access.write(output);
                },
            }
        }
        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            let (bytes, position) = unsafe { contracts::input(context) };
            let mut tag = 0u32;
            let status = unsafe { read_param_tag(bytes, position, &mut tag) };
            if status != ReadStatus::Success { return status; }
            let mut ty = ir::Ty::empty();
            let status = unsafe { ir::Ty::read(context, &mut ty) };
            if status != ReadStatus::Success { return status; }
            if tag == 0 { *output = Self::Value(ty); return ReadStatus::Success; }
            let mut access = ast::Access::empty();
            let status = unsafe { ast::Access::read(context, &mut access) };
            if status == ReadStatus::Success { *output = Self::Reference { ty, access }; }
            status
        }
    }
    contracts::codec!(ir::CallParameterKind);

    impl Native for ast::ContractKind {
        fn empty() -> Self { Self::Requires }
        unsafe fn write(&self, output: Slot) { unsafe { write_word(*self as u32, output, contracts::append) } }
        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            let (bytes, position) = unsafe { contracts::input(context) };
            unsafe { read_contract_kind(bytes, position, output) }
        }
    }
    contracts::codec!(ast::ContractKind);

    impl Native for ir::Scalar {
        fn empty() -> Self { Self::F32 }
        unsafe fn write(&self, output: Slot) { unsafe { write_scalar(*self as u8, output, contracts::append) } }
        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            let (bytes, position) = unsafe { contracts::input(context) };
            unsafe { read_scalar(bytes, position, output) }
        }
    }
    contracts::codec!(ir::Scalar);
};

crate::codec::contracts::codec!(ast::ContractPredicate);

crate::codec::contracts::codec!(ast::OutputCondition);

crate::codec::contracts::codec!(ir::CallParameter);

impl contracts::Native for ir::CallParameter {
    fn empty() -> Self {
        Self::new(contracts::empty())
    }
    unsafe fn write(&self, output: contracts::Slot) {
        unsafe { contracts::Native::write(&self.kind, output) }
    }
    unsafe fn read(context: contracts::Slot, output: &mut Self) -> ReadStatus {
        let mut kind = contracts::empty();
        let status =
            unsafe { <ir::CallParameterKind as contracts::Native>::read(context, &mut kind) };
        if status == ReadStatus::Success {
            *output = Self::new(kind);
        }
        status
    }
}
