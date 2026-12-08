//! 模块资源 ABI：标量值与实际字节布局；不传递 Rust 容器表示。
use crate::ir::layout::ScalarCode;
use crate::codec::{self, Decode, Encode, Reader, Writer};
use crate::{TemplateProgram, ir::*, native, spirv};
#[cfg(feature = "compiler")]
use crate::ast::Target;

// C 入口签名或本文件的字段／标签编码改变时，改变这一实际 ABI 身份。
pub const ABI: &[u8; 8] = b"BLRI\x35\0\0\0";
pub const RUNTIME_LIBRARY: &str = "@blink.application@";
// 非根资源静态包装声明的原C ABI，模块专属索引符号仍由原链接器绑定。
// Native linking emits the used symbols in byte order.
pub(crate) const MODULE_RUNTIME_SYMBOLS: &[&str] = &[
    "blink_allocate",
    "blink_complete_field",
    "blink_run",
    "blink_task_start",
    "blink_task_wait",
];
#[cfg(feature = "compiler")]
pub(crate) use build_artifact::{ByteField, decode_build_image};

#[cfg(feature = "linker")]
#[repr(u32)]
#[expect(dead_code, reason = "the B decoder produces every status")]
pub(crate) enum BuildImageStatus {
    Read = 0,
    Unsupported = 1,
    Truncated = 2,
    Trailing = 3,
}

#[cfg(feature = "linker")]
impl BuildImageStatus {
    pub(crate) fn is_build_image(self) -> std::io::Result<bool> {
        match self {
            Self::Read => Ok(true),
            Self::Unsupported => Ok(false),
            Self::Truncated => Err(std::io::Error::other("模块接口被截断")),
            Self::Trailing => Err(std::io::Error::other("模块接口有未消费内容")),
        }
    }
}

#[cfg(feature = "compiler")]
mod build_artifact {
    use super::BuildImageStatus;

    #[repr(C)]
    pub(crate) struct ByteField {
        pub(crate) bytes: *const u8,
        pub(crate) length: usize,
    }

    impl From<&[u8]> for ByteField {
        fn from(bytes: &[u8]) -> Self {
            Self { bytes: bytes.as_ptr(), length: bytes.len() }
        }
    }

    #[repr(C)]
    struct BuildImage {
        identity: ByteField,
        image: ByteField,
        contracts: ByteField,
        status: BuildImageStatus,
    }

    pub(crate) struct BuildImageFields<'a> {
        pub(crate) identity: &'a [u8],
        pub(crate) image: &'a [u8],
        pub(crate) contracts: Option<&'a [u8]>,
    }

    impl<'a> BuildImageFields<'a> {
        pub(crate) fn execution_image(self) -> std::io::Result<&'a [u8]> {
            if self.contracts.is_some() {
                return Err(std::io::Error::other("CPU entry object requires linking before execution"));
            }
            Ok(self.image)
        }
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.metadata_read::read_build_image"]
        fn read_build_image(input: ByteField) -> BuildImage;
    }

    pub(crate) fn decode_build_image(bytes: &[u8]) -> std::io::Result<BuildImageFields<'_>> {
        let fields = unsafe { read_build_image(bytes.into()) };
        if !fields.status.is_build_image()? {
            return Err(std::io::Error::new(std::io::ErrorKind::InvalidData, "不支持的入口构建映像"));
        }
        // Every field borrows the unchanged input snapshot.
        let slice = |field: ByteField| unsafe { std::slice::from_raw_parts(field.bytes, field.length) };
        Ok(BuildImageFields {
            identity: slice(fields.identity),
            image: slice(fields.image),
            contracts: (!fields.contracts.bytes.is_null()).then(|| slice(fields.contracts)),
        })
    }
}

mod image_codec {
    //! Physical typed construction for the existing B resource-image format.
    use super::*;
    use crate::codec::{
        ReadStatus,
        contracts::{self, Native, Read, Slot, Write, projected_record},
    };
    use std::collections::BTreeMap;

    unsafe fn read_variant<T: Native, E>(
        context: Slot,
        output: Slot,
        construct: impl FnOnce(T) -> E,
    ) -> ReadStatus {
        let mut value = T::empty();
        let status = unsafe { T::read(context, &mut value) };
        if status == ReadStatus::Success {
            unsafe {
                *output.cast::<E>() = construct(value);
            }
        }
        status
    }
    macro_rules! write_variant {
        ($value:expr,$output:expr,$payload:ty,$symbol:literal) => {{
            unsafe extern "C" {
                #[link_name=$symbol]
                fn write(
                    value: contracts::Address,
                    output: Slot,
                    payload: Write,
                    append: unsafe extern "C" fn(Slot, *const u8, usize),
                );
            }
            unsafe {
                write(
                    contracts::address($value),
                    $output,
                    contracts::write_value::<$payload>,
                    contracts::append,
                )
            }
        }};
    }
    projected_record!(@ [],crate::ast::ExternalName,"codec.resource_image::resource_write_external_name","codec.resource_image::resource_read_external_name",{
    library:String,
    symbol:String,
    },{});
    projected_record!(@ [],native::ModuleCode,"codec.resource_image::resource_write_module_code","codec.resource_image::resource_read_module_code",{
    sections:Vec<native::ModuleSection>,
    symbols:BTreeMap<String,(usize,u32)>,
    },{});
    projected_record!(@ [],native::ModuleSection,"codec.resource_image::resource_write_module_section","codec.resource_image::resource_read_module_section",{
    name:String,
    bytes:Vec<u8>,
    flags:u32,
    relocations:Vec<native::ModuleRelocation>,
    },{});
    projected_record!(@ [],native::ModuleRelocation,"codec.resource_image::resource_write_module_relocation","codec.resource_image::resource_read_module_relocation",{
    offset:usize,
    kind:u16,
    target:native::ModuleTarget,
    },{});
    projected_record!(@ [],native::Relocation,"codec.resource_image::resource_write_native_relocation","codec.resource_image::resource_read_native_relocation",{
    offset:usize,
    target:native::NativeSymbol,
    },{});
    projected_record!(@ [],native::NativeCode,"codec.resource_image::resource_write_native_code","codec.resource_image::resource_read_native_code",{
    bytes:Vec<u8>,
    relocations:Vec<native::Relocation>,
    stack_bytes:u32,
    calls:Vec<Option<usize>>,
    function_end:usize,
    unwind:Vec<u8>,
    },{
    #[cfg(feature = "compiler")] tail_regions: None,
    #[cfg(feature = "compiler")] tail_references: None,
    #[cfg(feature = "compiler")] sources: native::CodeSources::Unavailable,
    });
    projected_record!(@ [C],native::SortCode<C>,"codec.resource_image::resource_write_sort_code","codec.resource_image::resource_read_sort_code",{
    source:usize,
    target:usize,
    initialize:Vec<C>,
    histogram:C,
    scatter:C,
    gather:C,
    },{});
    projected_record!(@ [],spirv::ShaderCode,"codec.resource_image::resource_write_shader_code","codec.resource_image::resource_read_shader_code",{
    words:Vec<u32>,
    ranks:bool,
    },{});
    projected_record!(@ [],spirv::StageCode,"codec.resource_image::resource_write_gpu_stage_code","codec.resource_image::resource_read_gpu_stage_code",{
    main:Vec<u32>,
    tail:Option<Vec<u32>>,
    scan_add:Option<Vec<u32>>,
    finish:Option<(String,Vec<u32>)>,
    dispatch:Option<Vec<u32>>,
    selector:Option<Vec<u32>>,
    additional:Option<Vec<spirv::ShaderCode>>,
    },{});
    #[repr(C)]
    struct ModuleFields<T> {
        types: T,
        images: T,
    }

    unsafe extern "C" {
        #[link_name = "codec.resource_image::resource_write_module"]
        fn module_write(output: Slot, fields: ModuleFields<Slot>, host: ModuleFields<Write>);
        #[link_name = "codec.resource_image::resource_read_module"]
        fn module_read(context: Slot, fields: ModuleFields<Slot>, host: ModuleFields<Read>) -> ReadStatus;
    }

    unsafe fn write_module<C>(types: [&[Ty]; 2], images: &[Image<TemplateProgram, C>], output: Slot)
    where
        Image<TemplateProgram, C>: Native,
    {
        unsafe {
            module_write(output, ModuleFields {
                types: contracts::address(&types).cast_mut(),
                images: contracts::address(&images).cast_mut(),
            }, ModuleFields {
                types: contracts::write_slice_pair_value::<Ty>,
                images: contracts::write_slice_value::<Image<TemplateProgram, C>>,
            })
        }
    }

    unsafe fn read_module<F>(
        context: Slot, types: &mut Vec<Ty>, images: &mut F, read_images: Read,
    ) -> ReadStatus {
        unsafe {
            module_read(context, ModuleFields {
                types: contracts::slot(types),
                images: contracts::slot(images),
            }, ModuleFields {
                types: contracts::read_value::<Vec<Ty>>,
                images: read_images,
            })
        }
    }

    #[repr(C)]
    struct LinkedTaskType {
        value: *mut Ty,
        name: contracts::Bytes,
        fields: usize,
    }

    #[repr(C)]
    struct LinkedTaskTypes {
        inspect: unsafe extern "C" fn(*mut Ty, usize) -> LinkedTaskType,
        field: unsafe extern "C" fn(*const Ty, usize) -> contracts::Bytes,
        replace: unsafe extern "C" fn(*mut Ty, usize, usize, usize, contracts::Bytes),
    }

    unsafe extern "C" {
        #[link_name = "codec.type_layout::relocate_task_positions"]
        fn relocate_task_positions(types: *mut Ty, count: usize, base: usize,
            prefix: contracts::Bytes, host: LinkedTaskTypes);
    }

    unsafe extern "C" fn linked_task_type(types: *mut Ty, index: usize) -> LinkedTaskType {
        let value = unsafe { &mut *types.add(index) };
        LinkedTaskType { name: contracts::Bytes { data: value.name.as_ptr(), count: value.name.len() },
            fields: value.fields.len(), value }
    }

    unsafe extern "C" fn linked_task_field(ty: *const Ty, index: usize) -> contracts::Bytes {
        let ty = unsafe { &*ty };
        let name = &ty.fields[index].0;
        contracts::Bytes { data: name.as_ptr(), count: name.len() }
    }

    unsafe extern "C" fn replace_task_position(ty: *mut Ty, index: usize, start: usize, end: usize,
        digits: contracts::Bytes) {
        let ty = unsafe { &mut *ty };
        let digits = unsafe { digits.as_str() };
        ty.fields[index].0.replace_range(start..end, digits);
    }

    pub(super) fn read_linked_module<F>(
        reader: &mut codec::Reader<'_>, types: &mut Vec<Ty>, mut receive: F,
    ) -> codec::Result<()>
    where
        F: FnMut(Image<TemplateProgram, usize>),
    {
        unsafe extern "C" fn read_images<F: FnMut(Image<TemplateProgram, usize>)>(
            context: Slot, output: Slot,
        ) -> ReadStatus {
            unsafe { contracts::read_elements(context, &mut *output.cast::<F>()) }
        }
        let base = types.len();
        codec::types::reading::with_context(reader, |context| {
            let status = unsafe { read_module(context, types, &mut receive, read_images::<F>) };
            (status, ())
        })?;
        if base != 0 {
            // The code and data use the same module base. Only this factory's new records contain local indices.
            let module_types = &mut types[base..];
            let host = LinkedTaskTypes { inspect: linked_task_type, field: linked_task_field, replace: replace_task_position };
            let prefix = Ty::TASK_OWNED_REFERENCE_PREFIX;
            let prefix = contracts::Bytes { data: prefix.as_ptr(), count: prefix.len() };
            unsafe { relocate_task_positions(module_types.as_mut_ptr(), module_types.len(), base, prefix, host) };
        }
        Ok(())
    }

    impl<C> Native for Module<C>
    where
        Image<TemplateProgram, C>: Native,
    {
        fn empty() -> Self {
            Self { types: Vec::new(), images: Vec::new() }
        }
        unsafe fn write(&self, output: Slot) {
            unsafe { write_module([&self.types, &[]], &self.images, output) }
        }
        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            unsafe {
                read_module(context, &mut output.types, &mut output.images,
                    contracts::read_value::<Vec<Image<TemplateProgram, C>>>)
            }
        }
    }
    contracts::codec!(Module<native::NativeCode>);
    contracts::codec!(Module<usize>);

    #[cfg(feature = "compiler")]
    pub(super) fn linked_module_bytes(types: [&[Ty]; 2], images: &[Image<TemplateProgram, usize>]) -> Vec<u8> {
        let mut output = Writer::new(ABI.to_vec());
        unsafe { write_module(types, images, contracts::slot(&mut output)) };
        output.0
    }

    const _: () = {
        type Value = Image<TemplateProgram, native::NativeCode>;
        #[repr(C)]
        struct Variants {
            cpu: Read,
            gpu: Read,
        }
        unsafe extern "C" {
            #[link_name = "codec.resource_image::resource_read_image"]
            fn read(
                input: contracts::Bytes,
                position: *mut usize,
                context: Slot,
                output: Slot,
                host: Variants,
            ) -> ReadStatus;
        }
        unsafe extern "C" fn cpu(context: Slot, output: Slot) -> ReadStatus {
            unsafe {
                read_variant::<
                    native::ProgramImage<TemplateProgram>,
                    Image<TemplateProgram, native::NativeCode>,
                >(context, output, Value::Cpu)
            }
        }
        unsafe extern "C" fn gpu(context: Slot, output: Slot) -> ReadStatus {
            unsafe {
                read_variant::<
                    spirv::ProgramImage<TemplateProgram>,
                    Image<TemplateProgram, native::NativeCode>,
                >(context, output, Value::Gpu)
            }
        }
        impl Native for Image<TemplateProgram, native::NativeCode> {
            fn empty() -> Self {
                Self::Cpu(<native::ProgramImage<TemplateProgram> as Native>::empty())
            }
            unsafe fn write(&self, output: Slot) {
                match self {
                    Self::Cpu(value) => write_variant!(
                        value,
                        output,
                        native::ProgramImage<TemplateProgram>,
                        "codec.resource_image::resource_write_image_cpu"
                    ),
                    Self::Gpu(value) => write_variant!(
                        value,
                        output,
                        spirv::ProgramImage<TemplateProgram>,
                        "codec.resource_image::resource_write_image_gpu"
                    ),
                }
            }
            unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                let (input, position) = unsafe { contracts::input(context) };
                unsafe {
                    read(
                        input,
                        position,
                        context,
                        contracts::slot(output),
                        Variants { cpu: cpu, gpu: gpu },
                    )
                }
            }
        }
        impl crate::codec::Encode for Image<TemplateProgram, native::NativeCode> {
            fn encode(&self, w: &mut crate::codec::Writer) {
                contracts::encode(self, w)
            }
        }
        impl crate::codec::Decode for Image<TemplateProgram, native::NativeCode> {
            fn decode(r: &mut crate::codec::Reader<'_>) -> codec::Result<Self> {
                contracts::decode(r)
            }
        }
    };

    const _: () = {
        type Value = Image<TemplateProgram, usize>;
        #[repr(C)]
        struct Variants {
            cpu: Read,
            gpu: Read,
        }
        unsafe extern "C" {
            #[link_name = "codec.resource_image::resource_read_linked_image"]
            fn read(
                input: contracts::Bytes,
                position: *mut usize,
                context: Slot,
                output: Slot,
                host: Variants,
            ) -> ReadStatus;
        }
        unsafe extern "C" fn cpu(context: Slot, output: Slot) -> ReadStatus {
            unsafe {
                read_variant::<
                    native::ProgramImage<TemplateProgram, usize>,
                    Image<TemplateProgram, usize>,
                >(context, output, Value::Cpu)
            }
        }
        unsafe extern "C" fn gpu(context: Slot, output: Slot) -> ReadStatus {
            unsafe {
                read_variant::<spirv::ProgramImage<TemplateProgram>, Image<TemplateProgram, usize>>(
                    context,
                    output,
                    Value::Gpu,
                )
            }
        }
        impl Native for Image<TemplateProgram, usize> {
            fn empty() -> Self {
                Self::Cpu(<native::ProgramImage<TemplateProgram, usize> as Native>::empty())
            }
            unsafe fn write(&self, output: Slot) {
                match self {
                    Self::Cpu(value) => {
                        write_variant!(value,output,native::ProgramImage<TemplateProgram,usize>,"codec.resource_image::resource_write_linked_image_cpu")
                    }
                    Self::Gpu(value) => write_variant!(
                        value,
                        output,
                        spirv::ProgramImage<TemplateProgram>,
                        "codec.resource_image::resource_write_image_gpu"
                    ),
                }
            }
            unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                let (input, position) = unsafe { contracts::input(context) };
                unsafe {
                    read(
                        input,
                        position,
                        context,
                        contracts::slot(output),
                        Variants { cpu: cpu, gpu: gpu },
                    )
                }
            }
        }
        impl crate::codec::Encode for Image<TemplateProgram, usize> {
            fn encode(&self, w: &mut crate::codec::Writer) {
                contracts::encode(self, w)
            }
        }
        impl crate::codec::Decode for Image<TemplateProgram, usize> {
            fn decode(r: &mut crate::codec::Reader<'_>) -> codec::Result<Self> {
                contracts::decode(r)
            }
        }
    };

    const _: () = {
        type Value = native::ModuleTarget;
        #[repr(C)]
        struct Variants {
            section: Read,
            import: Read,
        }
        unsafe extern "C" {
            #[link_name = "codec.resource_image::resource_read_module_target"]
            fn read(
                input: contracts::Bytes,
                position: *mut usize,
                context: Slot,
                output: Slot,
                host: Variants,
            ) -> ReadStatus;
        }
        unsafe extern "C" fn section(context: Slot, output: Slot) -> ReadStatus {
            #[repr(C)]
            struct Fields {
                section: Slot,
                value: Slot,
            }
            #[repr(C)]
            struct Reader {
                section: Read,
                value: Read,
            }
            unsafe extern "C" {
                #[link_name = "codec.resource_image::resource_read_module_target_section_fields"]
                fn read(context: Slot, fields: Fields, host: Reader) -> ReadStatus;
            }
            let mut section = <usize as Native>::empty();
            let mut value = <u32 as Native>::empty();
            let status = unsafe {
                read(
                    context,
                    Fields {
                        section: contracts::slot(&mut section),
                        value: contracts::slot(&mut value),
                    },
                    Reader {
                        section: contracts::read_value::<usize>,
                        value: contracts::read_value::<u32>,
                    },
                )
            };
            if status == ReadStatus::Success {
                unsafe {
                    *output.cast::<native::ModuleTarget>() = Value::Section { section, value };
                }
            }
            status
        }
        unsafe extern "C" fn import(context: Slot, output: Slot) -> ReadStatus {
            unsafe {
                read_variant::<crate::ast::ExternalName, native::ModuleTarget>(
                    context,
                    output,
                    Value::Import,
                )
            }
        }
        impl Native for native::ModuleTarget {
            fn empty() -> Self {
                Self::Section {
                    section: <usize as Native>::empty(),
                    value: <u32 as Native>::empty(),
                }
            }
            unsafe fn write(&self, output: Slot) {
                match self {
                    Self::Section { section, value } => {
                        #[repr(C)]
                        struct Fields {
                            section: Slot,
                            value: Slot,
                        }
                        #[repr(C)]
                        struct Writer {
                            section: Write,
                            value: Write,
                        }
                        unsafe extern "C" {
                            #[link_name = "codec.resource_image::resource_write_module_target_section"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Writer,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                output,
                                Fields {
                                    section: contracts::address(section).cast_mut(),
                                    value: contracts::address(value).cast_mut(),
                                },
                                Writer {
                                    section: contracts::write_value::<usize>,
                                    value: contracts::write_value::<u32>,
                                },
                                contracts::append,
                            );
                        }
                    }
                    Self::Import(value) => write_variant!(
                        value,
                        output,
                        crate::ast::ExternalName,
                        "codec.resource_image::resource_write_module_target_import"
                    ),
                }
            }
            unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                let (input, position) = unsafe { contracts::input(context) };
                unsafe {
                    read(
                        input,
                        position,
                        context,
                        contracts::slot(output),
                        Variants {
                            section: section,
                            import: import,
                        },
                    )
                }
            }
        }
        impl crate::codec::Encode for native::ModuleTarget {
            fn encode(&self, w: &mut crate::codec::Writer) {
                contracts::encode(self, w)
            }
        }
        impl crate::codec::Decode for native::ModuleTarget {
            fn decode(r: &mut crate::codec::Reader<'_>) -> codec::Result<Self> {
                contracts::decode(r)
            }
        }
    };

    const _: () = {
        type Value = native::NativeSymbol;
        #[repr(C)]
        struct Variants {
            print: Read,
            external: Read,
            function: Read,
        }
        unsafe extern "C" {
            #[link_name = "codec.resource_image::resource_read_native_symbol"]
            fn read(
                input: contracts::Bytes,
                position: *mut usize,
                context: Slot,
                output: Slot,
                host: Variants,
            ) -> ReadStatus;
        }
        unsafe extern "C" fn print(context: Slot, output: Slot) -> ReadStatus {
            unsafe { read_variant::<Scalar, native::NativeSymbol>(context, output, Value::Print) }
        }
        unsafe extern "C" fn external(context: Slot, output: Slot) -> ReadStatus {
            unsafe {
                read_variant::<crate::ast::ExternalName, native::NativeSymbol>(
                    context,
                    output,
                    Value::External,
                )
            }
        }
        unsafe extern "C" fn function(context: Slot, output: Slot) -> ReadStatus {
            unsafe { read_variant::<String, native::NativeSymbol>(context, output, Value::Function) }
        }
        impl Native for native::NativeSymbol {
            fn empty() -> Self {
                Self::Print(<Scalar as Native>::empty())
            }
            unsafe fn write(&self, output: Slot) {
                match self {
                    Self::Print(value) => write_variant!(
                        value,
                        output,
                        Scalar,
                        "codec.resource_image::resource_write_native_symbol_print"
                    ),
                    Self::External(value) => write_variant!(
                        value,
                        output,
                        crate::ast::ExternalName,
                        "codec.resource_image::resource_write_native_symbol_external"
                    ),
                    Self::Function(value) => write_variant!(
                        value,
                        output,
                        String,
                        "codec.resource_image::resource_write_native_symbol_function"
                    ),
                }
            }
            unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                let (input, position) = unsafe { contracts::input(context) };
                unsafe {
                    read(
                        input,
                        position,
                        context,
                        contracts::slot(output),
                        Variants {
                            print: print,
                            external: external,
                            function: function,
                        },
                    )
                }
            }
        }
        impl crate::codec::Encode for native::NativeSymbol {
            fn encode(&self, w: &mut crate::codec::Writer) {
                contracts::encode(self, w)
            }
        }
        impl crate::codec::Decode for native::NativeSymbol {
            fn decode(r: &mut crate::codec::Reader<'_>) -> codec::Result<Self> {
                contracts::decode(r)
            }
        }
    };

    const _: () = {
        type Value = native::RangeResult;
        #[repr(C)]
        struct Variants {
            none: Read,
            values: Read,
        }
        unsafe extern "C" {
            #[link_name = "codec.resource_image::resource_read_range_result"]
            fn read(
                input: contracts::Bytes,
                position: *mut usize,
                context: Slot,
                output: Slot,
                host: Variants,
            ) -> ReadStatus;
        }
        unsafe extern "C" fn none(context: Slot, output: Slot) -> ReadStatus {
            let _ = context;
            unsafe {
                *output.cast::<native::RangeResult>() = Value::None;
            }
            ReadStatus::Success
        }
        unsafe extern "C" fn values(context: Slot, output: Slot) -> ReadStatus {
            unsafe { read_variant::<usize, native::RangeResult>(context, output, Value::Values) }
        }
        impl Native for native::RangeResult {
            fn empty() -> Self {
                Self::None
            }
            unsafe fn write(&self, output: Slot) {
                match self {
                    Self::None => {
                        unsafe extern "C" {
                            #[link_name = "codec.resource_image::resource_write_range_result_none"]
                            fn write(
                                output: Slot,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(output, contracts::append);
                        }
                    }
                    Self::Values(value) => write_variant!(
                        value,
                        output,
                        usize,
                        "codec.resource_image::resource_write_range_result_values"
                    ),
                }
            }
            unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                let (input, position) = unsafe { contracts::input(context) };
                unsafe {
                    read(
                        input,
                        position,
                        context,
                        contracts::slot(output),
                        Variants {
                            none: none,
                            values: values,
                        },
                    )
                }
            }
        }
        impl crate::codec::Encode for native::RangeResult {
            fn encode(&self, w: &mut crate::codec::Writer) {
                contracts::encode(self, w)
            }
        }
        impl crate::codec::Decode for native::RangeResult {
            fn decode(r: &mut crate::codec::Reader<'_>) -> codec::Result<Self> {
                contracts::decode(r)
            }
        }
    };

    const _: () = {
        type Value<C> = native::ContinuationCode<C>;
        #[repr(C)]
        struct Variants {
            reduction_tail: Read,
            scan_add: Read,
            compact_scatter: Read,
            segmented_finish: Read,
            scan: Read,
        }
        unsafe extern "C" {
            #[link_name = "codec.resource_image::resource_read_continuation_code"]
            fn read(
                input: contracts::Bytes,
                position: *mut usize,
                context: Slot,
                output: Slot,
                host: Variants,
            ) -> ReadStatus;
        }
        unsafe extern "C" fn reduction_tail<C: Native>(context: Slot, output: Slot) -> ReadStatus {
            unsafe {
                read_variant::<C, native::ContinuationCode<C>>(
                    context,
                    output,
                    Value::<C>::ReductionTail,
                )
            }
        }
        unsafe extern "C" fn scan_add<C: Native>(context: Slot, output: Slot) -> ReadStatus {
            unsafe {
                read_variant::<C, native::ContinuationCode<C>>(context, output, Value::<C>::ScanAdd)
            }
        }
        unsafe extern "C" fn compact_scatter<C: Native>(context: Slot, output: Slot) -> ReadStatus {
            unsafe {
                read_variant::<C, native::ContinuationCode<C>>(
                    context,
                    output,
                    Value::<C>::CompactScatter,
                )
            }
        }
        unsafe extern "C" fn segmented_finish<C: Native>(context: Slot, output: Slot) -> ReadStatus {
            unsafe {
                read_variant::<C, native::ContinuationCode<C>>(
                    context,
                    output,
                    Value::<C>::SegmentedFinish,
                )
            }
        }
        unsafe extern "C" fn scan<C: Native>(context: Slot, output: Slot) -> ReadStatus {
            #[repr(C)]
            struct Fields {
                prefix: Slot,
                apply: Slot,
                source: Slot,
                target: Slot,
            }
            #[repr(C)]
            struct Reader {
                prefix: Read,
                apply: Read,
                source: Read,
                target: Read,
            }
            unsafe extern "C" {
                #[link_name = "codec.resource_image::resource_read_continuation_code_scan_fields"]
                fn read(context: Slot, fields: Fields, host: Reader) -> ReadStatus;
            }
            let mut prefix = <C as Native>::empty();
            let mut apply = <C as Native>::empty();
            let mut source = <usize as Native>::empty();
            let mut target = <usize as Native>::empty();
            let status = unsafe {
                read(
                    context,
                    Fields {
                        prefix: contracts::slot(&mut prefix),
                        apply: contracts::slot(&mut apply),
                        source: contracts::slot(&mut source),
                        target: contracts::slot(&mut target),
                    },
                    Reader {
                        prefix: contracts::read_value::<C>,
                        apply: contracts::read_value::<C>,
                        source: contracts::read_value::<usize>,
                        target: contracts::read_value::<usize>,
                    },
                )
            };
            if status == ReadStatus::Success {
                unsafe {
                    *output.cast::<native::ContinuationCode<C>>() = Value::<C>::Scan {
                        prefix,
                        apply,
                        source,
                        target,
                    };
                }
            }
            status
        }
        impl<C: Native> Native for native::ContinuationCode<C> {
            fn empty() -> Self {
                Self::ReductionTail(<C as Native>::empty())
            }
            unsafe fn write(&self, output: Slot) {
                match self {
                    Self::ReductionTail(value) => write_variant!(
                        value,
                        output,
                        C,
                        "codec.resource_image::resource_write_continuation_code_reduction_tail"
                    ),
                    Self::ScanAdd(value) => write_variant!(
                        value,
                        output,
                        C,
                        "codec.resource_image::resource_write_continuation_code_scan_add"
                    ),
                    Self::CompactScatter(value) => write_variant!(
                        value,
                        output,
                        C,
                        "codec.resource_image::resource_write_continuation_code_compact_scatter"
                    ),
                    Self::SegmentedFinish(value) => write_variant!(
                        value,
                        output,
                        C,
                        "codec.resource_image::resource_write_continuation_code_segmented_finish"
                    ),
                    Self::Scan {
                        prefix,
                        apply,
                        source,
                        target,
                    } => {
                        #[repr(C)]
                        struct Fields {
                            prefix: Slot,
                            apply: Slot,
                            source: Slot,
                            target: Slot,
                        }
                        #[repr(C)]
                        struct Writer {
                            prefix: Write,
                            apply: Write,
                            source: Write,
                            target: Write,
                        }
                        unsafe extern "C" {
                            #[link_name = "codec.resource_image::resource_write_continuation_code_scan"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Writer,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                output,
                                Fields {
                                    prefix: contracts::address(prefix).cast_mut(),
                                    apply: contracts::address(apply).cast_mut(),
                                    source: contracts::address(source).cast_mut(),
                                    target: contracts::address(target).cast_mut(),
                                },
                                Writer {
                                    prefix: contracts::write_value::<C>,
                                    apply: contracts::write_value::<C>,
                                    source: contracts::write_value::<usize>,
                                    target: contracts::write_value::<usize>,
                                },
                                contracts::append,
                            );
                        }
                    }
                }
            }
            unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                let (input, position) = unsafe { contracts::input(context) };
                unsafe {
                    read(
                        input,
                        position,
                        context,
                        contracts::slot(output),
                        Variants {
                            reduction_tail: reduction_tail::<C>,
                            scan_add: scan_add::<C>,
                            compact_scatter: compact_scatter::<C>,
                            segmented_finish: segmented_finish::<C>,
                            scan: scan::<C>,
                        },
                    )
                }
            }
        }
        impl<C: Native> crate::codec::Encode for native::ContinuationCode<C> {
            fn encode(&self, w: &mut crate::codec::Writer) {
                contracts::encode(self, w)
            }
        }
        impl<C: Native> crate::codec::Decode for native::ContinuationCode<C> {
            fn decode(r: &mut crate::codec::Reader<'_>) -> codec::Result<Self> {
                contracts::decode(r)
            }
        }
    };

    const _: () = {
        type Value<C> = native::StageCode<C>;
        #[repr(C)]
        struct Variants {
            element: Read,
            sort: Read,
        }
        unsafe extern "C" {
            #[link_name = "codec.resource_image::resource_read_cpu_stage_code"]
            fn read(
                input: contracts::Bytes,
                position: *mut usize,
                context: Slot,
                output: Slot,
                host: Variants,
            ) -> ReadStatus;
        }
        unsafe extern "C" fn element<C: Native>(context: Slot, output: Slot) -> ReadStatus {
            #[repr(C)]
            struct Fields {
                main: Slot,
                continuation: Slot,
                result: Slot,
            }
            #[repr(C)]
            struct Reader {
                main: Read,
                continuation: Read,
                result: Read,
            }
            unsafe extern "C" {
                #[link_name = "codec.resource_image::resource_read_cpu_stage_code_element_fields"]
                fn read(context: Slot, fields: Fields, host: Reader) -> ReadStatus;
            }
            let mut main = <C as Native>::empty();
            let mut continuation = <Option<native::ContinuationCode<C>> as Native>::empty();
            let mut result = <native::RangeResult as Native>::empty();
            let status = unsafe {
                read(
                    context,
                    Fields {
                        main: contracts::slot(&mut main),
                        continuation: contracts::slot(&mut continuation),
                        result: contracts::slot(&mut result),
                    },
                    Reader {
                        main: contracts::read_value::<C>,
                        continuation: contracts::read_value::<Option<native::ContinuationCode<C>>>,
                        result: contracts::read_value::<native::RangeResult>,
                    },
                )
            };
            if status == ReadStatus::Success {
                unsafe {
                    *output.cast::<native::StageCode<C>>() = Value::<C>::Element {
                        main,
                        continuation,
                        result,
                    };
                }
            }
            status
        }
        unsafe extern "C" fn sort<C: Native>(context: Slot, output: Slot) -> ReadStatus {
            unsafe {
                read_variant::<native::SortCode<C>, native::StageCode<C>>(
                    context,
                    output,
                    Value::<C>::Sort,
                )
            }
        }
        impl<C: Native> Native for native::StageCode<C> {
            fn empty() -> Self {
                Self::Element {
                    main: <C as Native>::empty(),
                    continuation: <Option<native::ContinuationCode<C>> as Native>::empty(),
                    result: <native::RangeResult as Native>::empty(),
                }
            }
            unsafe fn write(&self, output: Slot) {
                match self {
                    Self::Element {
                        main,
                        continuation,
                        result,
                    } => {
                        #[repr(C)]
                        struct Fields {
                            main: Slot,
                            continuation: Slot,
                            result: Slot,
                        }
                        #[repr(C)]
                        struct Writer {
                            main: Write,
                            continuation: Write,
                            result: Write,
                        }
                        unsafe extern "C" {
                            #[link_name = "codec.resource_image::resource_write_cpu_stage_code_element"]
                            fn write(
                                output: Slot,
                                fields: Fields,
                                host: Writer,
                                append: unsafe extern "C" fn(Slot, *const u8, usize),
                            );
                        }
                        unsafe {
                            write(
                                output,
                                Fields {
                                    main: contracts::address(main).cast_mut(),
                                    continuation: contracts::address(continuation).cast_mut(),
                                    result: contracts::address(result).cast_mut(),
                                },
                                Writer {
                                    main: contracts::write_value::<C>,
                                    continuation: contracts::write_value::<
                                        Option<native::ContinuationCode<C>>,
                                    >,
                                    result: contracts::write_value::<native::RangeResult>,
                                },
                                contracts::append,
                            );
                        }
                    }
                    Self::Sort(value) => write_variant!(
                        value,
                        output,
                        native::SortCode<C>,
                        "codec.resource_image::resource_write_cpu_stage_code_sort"
                    ),
                }
            }
            unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                let (input, position) = unsafe { contracts::input(context) };
                unsafe {
                    read(
                        input,
                        position,
                        context,
                        contracts::slot(output),
                        Variants {
                            element: element::<C>,
                            sort: sort::<C>,
                        },
                    )
                }
            }
        }
        impl<C: Native> crate::codec::Encode for native::StageCode<C> {
            fn encode(&self, w: &mut crate::codec::Writer) {
                contracts::encode(self, w)
            }
        }
        impl<C: Native> crate::codec::Decode for native::StageCode<C> {
            fn decode(r: &mut crate::codec::Reader<'_>) -> codec::Result<Self> {
                contracts::decode(r)
            }
        }
    };
    macro_rules! native_image {
        ($code:ty) => {
            const _: () = {
                #[repr(C)]
                struct Fields {
                    plan: Slot,
                    stages: Slot,
                    functions: Slot,
                    resources: Slot,
                    module_code: Slot,
                }
                #[repr(C)]
                struct Writer {
                    plan: Write,
                    stages: Write,
                    functions: Write,
                    resources: Write,
                    module_code: Write,
                }
                #[repr(C)]
                struct Reader {
                    plan: Read,
                    stages: Read,
                    functions: Read,
                    resources: Read,
                    module_code: Read,
                }
                unsafe extern "C" {
                    #[link_name = "codec.resource_image::resource_write_native_image"]
                    fn write(output: Slot, fields: Fields, host: Writer);
                    #[link_name = "codec.resource_image::resource_read_native_image"]
                    fn read(context: Slot, fields: Fields, host: Reader) -> ReadStatus;
                }
                impl<P> Native for native::ProgramImage<P, $code> {
                    fn empty() -> Self {
                        unsafe {
                            Self::from_compiler_output(
                                ExecutionPlan::empty(),
                                Vec::new(),
                                Vec::new(),
                                None,
                            )
                        }
                    }
                    unsafe fn write(&self, output: Slot) {
                        let stages = self.stages();
                        let functions = self.functions();
                        unsafe {
                            write(
                                output,
                                Fields {
                                    plan: contracts::address(self.program()).cast_mut(),
                                    stages: contracts::address(&stages).cast_mut(),
                                    functions: contracts::address(&functions).cast_mut(),
                                    resources: contracts::address(&self.resources).cast_mut(),
                                    module_code: contracts::address(&self.module_code).cast_mut(),
                                },
                                Writer {
                                    plan: contracts::write_value::<ExecutionPlan>,
                                    stages: contracts::write_slice_value::<native::StageCode<$code>>,
                                    functions: contracts::write_slice_value::<(String, $code)>,
                                    resources: contracts::write_value::<Option<Module<$code>>>,
                                    module_code: contracts::write_value::<Option<native::ModuleCode>>,
                                },
                            )
                        }
                    }
                    unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                        let mut program = <ExecutionPlan as Native>::empty();
                        let mut stages = <Vec<native::StageCode<$code>> as Native>::empty();
                        let mut functions = <Vec<(String, $code)> as Native>::empty();
                        let mut resources = <Option<Module<$code>> as Native>::empty();
                        let mut module_code = <Option<native::ModuleCode> as Native>::empty();
                        let status = unsafe {
                            read(
                                context,
                                Fields {
                                    plan: contracts::slot(&mut program),
                                    stages: contracts::slot(&mut stages),
                                    functions: contracts::slot(&mut functions),
                                    resources: contracts::slot(&mut resources),
                                    module_code: contracts::slot(&mut module_code),
                                },
                                Reader {
                                    plan: contracts::read_value::<ExecutionPlan>,
                                    stages: contracts::read_value::<Vec<native::StageCode<$code>>>,
                                    functions: contracts::read_value::<Vec<(String, $code)>>,
                                    resources: contracts::read_value::<Option<Module<$code>>>,
                                    module_code: contracts::read_value::<Option<native::ModuleCode>>,
                                },
                            )
                        };
                        if status == ReadStatus::Success {
                            let mut image = unsafe {
                                Self::from_compiler_output(program, stages, functions, resources)
                            };
                            image.module_code = module_code;
                            *output = image;
                        }
                        status
                    }
                }
                impl<P> crate::codec::Encode for native::ProgramImage<P, $code> {
                    fn encode(&self, w: &mut crate::codec::Writer) {
                        contracts::encode(self, w)
                    }
                }
                impl<P> crate::codec::Decode for native::ProgramImage<P, $code> {
                    fn decode(r: &mut crate::codec::Reader<'_>) -> codec::Result<Self> {
                        contracts::decode(r)
                    }
                }
            };
        };
    }
    native_image!(native::NativeCode);
    native_image!(usize);
    const _: () = {
        #[repr(C)]
        struct Fields {
            plan: Slot,
            stages: Slot,
        }
        #[repr(C)]
        struct Writer {
            plan: Write,
            stages: Write,
            writable_textures: unsafe extern "C" fn(Slot) -> u32,
            stage_count: unsafe extern "C" fn(Slot) -> usize,
            texture_slots: unsafe extern "C" fn(Slot, usize, Slot),
        }
        #[repr(C)]
        struct Reader {
            plan: Read,
            stages: Read,
            writable_textures: unsafe extern "C" fn(Slot) -> u32,
            stage_count: unsafe extern "C" fn(Slot) -> usize,
            texture_slots: unsafe extern "C" fn(Slot, Slot, usize) -> ReadStatus,
        }
        unsafe extern "C" fn writable_textures(plan: Slot) -> u32 {
            u32::from(unsafe { &*plan.cast::<ExecutionPlan>() }.has_writable_textures())
        }
        unsafe extern "C" fn stage_count(plan: Slot) -> usize {
            unsafe { &*plan.cast::<ExecutionPlan>() }.stages().len()
        }
        unsafe extern "C" fn write_texture_slots(plan: Slot, index: usize, output: Slot) {
            let stage = &unsafe { &*plan.cast::<ExecutionPlan>() }.stages()[index];
            unsafe { stage.texture_slots.write(output) };
        }
        unsafe extern "C" fn read_texture_slots(context: Slot, plan: Slot, index: usize) -> ReadStatus {
            let stage = &mut unsafe { &mut *plan.cast::<ExecutionPlan>() }.stages[index];
            unsafe { Native::read(context, &mut stage.texture_slots) }
        }
        unsafe extern "C" {
            #[link_name = "codec.resource_image::resource_write_gpu_image"]
            fn write(output: Slot, fields: Fields, host: Writer);
            #[link_name = "codec.resource_image::resource_read_gpu_image"]
            fn read(context: Slot, fields: Fields, host: Reader) -> ReadStatus;
        }
        impl<P> Native for spirv::ProgramImage<P> {
            fn empty() -> Self {
                unsafe { Self::from_compiler_output(ExecutionPlan::empty(), Vec::new()) }
            }
            unsafe fn write(&self, output: Slot) {
                let stages = self.stages();
                unsafe {
                    write(
                        output,
                        Fields {
                            plan: contracts::address(self.program()).cast_mut(),
                            stages: contracts::address(&stages).cast_mut(),
                        },
                        Writer {
                            plan: contracts::write_value::<ExecutionPlan>,
                            stages: contracts::write_slice_value::<spirv::StageCode>,
                            writable_textures,
                            stage_count,
                            texture_slots: write_texture_slots,
                        },
                    )
                }
            }
            unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
                let mut program = ExecutionPlan::empty();
                let mut stages = Vec::<spirv::StageCode>::new();
                let status = unsafe {
                    read(
                        context,
                        Fields {
                            plan: contracts::slot(&mut program),
                            stages: contracts::slot(&mut stages),
                        },
                        Reader {
                            plan: contracts::read_value::<ExecutionPlan>,
                            stages: contracts::read_value::<Vec<spirv::StageCode>>,
                            writable_textures,
                            stage_count,
                            texture_slots: read_texture_slots,
                        },
                    )
                };
                if status == ReadStatus::Success {
                    *output = unsafe { Self::from_compiler_output(program, stages) };
                }
                status
            }
        }
        impl<P> crate::codec::Encode for spirv::ProgramImage<P> {
            fn encode(&self, w: &mut crate::codec::Writer) {
                contracts::encode(self, w)
            }
        }
        impl<P> crate::codec::Decode for spirv::ProgramImage<P> {
            fn decode(r: &mut crate::codec::Reader<'_>) -> codec::Result<Self> {
                contracts::decode(r)
            }
        }
    };
}
mod module_image;
mod library_buffer;
pub use library_buffer::LibraryBuffer;
pub use module_image::{ModuleImage, ModuleFactory};
/// 字段共同保证的闭区间，按原Scalar有序位编码；仅同步借用，不拥有存储。
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct ElementInterval {
    pub lower: u64,
    pub upper: u64,
}
/// 根Frame中的存储引用；offset为记录内字节偏移，不交接另一份存储所有权。
#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct DatasetBinding {
    pub handle: u32,
    pub offset: u32,
}
pub const F32: u32 = ScalarCode::F32 as u32;
pub const U32: u32 = ScalarCode::U32 as u32;
pub const I32: u32 = ScalarCode::I32 as u32;
pub const BOOL: u32 = ScalarCode::Bool as u32;
pub const U64: u32 = ScalarCode::U64 as u32;
pub const I64: u32 = ScalarCode::I64 as u32;
pub const F64: u32 = ScalarCode::F64 as u32;
pub const U8: u32 = ScalarCode::U8 as u32;
pub const I8: u32 = ScalarCode::I8 as u32;
pub const U16: u32 = ScalarCode::U16 as u32;
pub const I16: u32 = ScalarCode::I16 as u32;
// 模块资源 C ABI 的标量：u32 标签与 C union 载荷；所有权仍由实际调用者保持。
#[repr(C, u32)]
#[derive(Clone, Copy, Debug)]
pub enum Value {
    F32(f32) = F32,
    U32(u32) = U32,
    I32(i32) = I32,
    Bool(bool) = BOOL,
    U64(u64) = U64,
    I64(i64) = I64, F64(f64) = F64,
    U8(u8) = U8,
    I8(i8) = I8,
    U16(u16) = U16,
    I16(i16) = I16,
}

#[derive(Clone, Debug)]
pub enum Image<P = TemplateProgram, C = native::NativeCode> {
    Cpu(native::ProgramImage<P, C>),
    Gpu(spirv::ProgramImage<P>),
}
impl<P, C> std::ops::Deref for Image<P, C> {
    type Target = ExecutionPlan;
    fn deref(&self) -> &ExecutionPlan {
        match self { Self::Cpu(image) => image.program(), Self::Gpu(image) => image.program() }
    }
}
impl<P, C> Image<P, C> {
    pub fn into_cpu(self) -> Result<native::ProgramImage<P, C>, &'static str> {
        match self { Self::Cpu(image) => Ok(image), Self::Gpu(_) => Err("GPU映像不能作为CPU机器码装入") }
    }
    pub fn into_gpu(self) -> Result<spirv::ProgramImage<P>, &'static str> {
        match self { Self::Gpu(image) => Ok(image), Self::Cpu(_) => Err("CPU映像不能作为SPIR-V装入") }
    }
}
#[derive(Clone, Debug)]
pub struct Module<C = native::NativeCode> {
    pub types: Vec<Ty>,
    pub images: Vec<Image<TemplateProgram, C>>,
}

impl Module {
    pub(crate) fn entry_link(&mut self) -> Option<native::ModuleLink<'_>> {
        // The selected entry produces one root; module_link visits its nested CPU resources.
        self.images.iter_mut().find_map(|image| match image {
            Image::Cpu(image) => Some(image.module_link()),
            Image::Gpu(_) => None,
        })
    }
}
#[cfg(feature = "compiler")]
mod compilation {
    use super::*;
    use crate::application::NativeFunction;
    use std::{ffi::c_void, ptr, slice};

    type CpuStage = (ExecutionStage, native::StageCode);
    type GpuStage = (ExecutionStage, spirv::StageCode);

    #[derive(Clone, Copy)]
    #[repr(u32)]
    enum ResourceWork {
        Cpu,
        Gpu,
        GpuPageError,
        Root,
        Function,
    }

    enum Emitted {
        Cpu(CpuStage),
        Gpu(GpuStage),
        Root(native::NativeCode),
        Function(FunctionCode),
    }

    #[repr(C)]
    struct EmissionInputs { programs: usize, functions: usize, root: u32 }

    #[repr(C)]
    struct ResourceRange {
        slot: usize,
        stages: usize,
        work: ResourceWork,
    }

    #[repr(C)]
    struct ResourceBatch {
        ranges: *const ResourceRange,
        count: usize,
        jobs: usize,
        cpu_stages: usize,
        gpu_stages: usize,
    }

    struct ResourceJobs<I> {
        jobs: I,
        remaining: usize,
    }

    impl<I: Iterator> Iterator for ResourceJobs<I> {
        type Item = I::Item;

        fn next(&mut self) -> Option<Self::Item> {
            let job = self.jobs.next()?;
            self.remaining -= 1;
            Some(job)
        }

        fn size_hint(&self) -> (usize, Option<usize>) {
            (self.remaining, Some(self.remaining))
        }
    }

    impl<I: Iterator> ExactSizeIterator for ResourceJobs<I> {}

    impl ResourceBatch {
        // B holds the ranges until the worker batch has joined.
        unsafe fn jobs(&self) -> impl ExactSizeIterator<Item = (usize, usize, ResourceWork)> + Send + '_ {
            let ranges = unsafe { slice::from_raw_parts(self.ranges, self.count) };
            let jobs = ranges.iter().flat_map(|range| {
                (0..range.stages).map(move |stage| (range.slot, stage, range.work))
            });
            ResourceJobs { jobs, remaining: self.jobs }
        }
    }

    struct GpuProgram {
        index: usize,
        requirements: DeviceRequirements,
        buffers: ExecutionBuffers,
    }

    #[repr(C)]
    struct ResourceProgram { stages: usize, work: ResourceWork }

    #[repr(C)]
    struct PreparedGpu { slot: usize, work: ResourceWork }

    #[repr(C)]
    struct ResourceHost {
        describe: unsafe extern "C" fn(*const c_void, usize) -> ResourceProgram,
        prepare_gpu: unsafe extern "C" fn(*mut c_void, usize) -> PreparedGpu,
        compile: unsafe extern "C" fn(*mut c_void, ResourceBatch) -> u32,
        emit_cpu: unsafe extern "C" fn(*mut c_void, usize, usize),
        emit_gpu: unsafe extern "C" fn(*mut c_void, usize, usize),
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.build_schedule::compile_native_emission"]
        fn run_emission(inputs: EmissionInputs, context: *mut c_void, host: ResourceHost);
    }

    pub(super) struct Emission<C> {
        pub root: Option<native::NativeCode>,
        pub functions: Vec<FunctionCode>,
        pub images: Vec<Image<TemplateProgram, C>>,
    }

    struct ResourceCompiler<'a, F, C> {
        programs: &'a [(Target, Program)],
        worker: &'a crate::compiler::Worker,
        body: Option<&'a ValueCode>,
        functions: Vec<NativeFunction<'a>>,
        cpu_stage: F,
        gpu_programs: Vec<GpuProgram>,
        gpu_errors: Vec<&'static str>,
        cpu: std::vec::IntoIter<CpuStage>,
        gpu: std::vec::IntoIter<GpuStage>,
        result: Emission<C>,
        error: Option<std::io::Error>,
    }

    impl<F, C> ResourceCompiler<'_, F, C>
    where F: FnMut(native::StageCode) -> native::StageCode<C> {
        unsafe extern "C" fn program(context: *const c_void, index: usize) -> ResourceProgram {
            let state = unsafe { &*context.cast::<Self>() };
            let (target, program) = &state.programs[index];
            let work = if *target == Target::Cpu { ResourceWork::Cpu } else { ResourceWork::Gpu };
            ResourceProgram { stages: program.stages().len(), work }
        }

        unsafe extern "C" fn prepare_gpu(context: *mut c_void, index: usize) -> PreparedGpu {
            let state = unsafe { &mut *context.cast::<Self>() };
            let program = &state.programs[index].1;
            match spirv::program::check_shader_pages(program) {
                Ok(()) => {
                    let slot = state.gpu_programs.len();
                    let (requirements, buffers) = crate::ir::dataflow::image_requirements(program);
                    state.gpu_programs.push(GpuProgram { index, requirements, buffers });
                    PreparedGpu { slot, work: ResourceWork::Gpu }
                }
                Err(error) => {
                    let slot = state.gpu_errors.len();
                    state.gpu_errors.push(error);
                    PreparedGpu { slot, work: ResourceWork::GpuPageError }
                }
            }
        }

        unsafe extern "C" fn compile(context: *mut c_void, batch: ResourceBatch) -> u32 {
            let state = unsafe { &mut *context.cast::<Self>() };
            let programs = state.programs;
            let gpu_programs = &state.gpu_programs;
            let errors = &state.gpu_errors;
            let body = state.body;
            let function_count = state.functions.len();
            let mut functions = std::mem::take(&mut state.functions).into_iter();
            let jobs = unsafe { batch.jobs() }.map(|(slot, stage, work)| {
                let function = match work {
                    ResourceWork::Function => functions.next(),
                    _ => None,
                };
                (slot, stage, work, function)
            });
            let compiled = crate::parallel::try_map(state.worker, jobs, |_| (), |_, (slot, stage, work, function)| {
                match work {
                    ResourceWork::Root => native::emit_application(body.unwrap()).map(Emitted::Root),
                    ResourceWork::Function => function.unwrap().emit().map(Emitted::Function),
                    ResourceWork::Cpu => native::program::compile_stage(&programs[slot].1, stage).map(Emitted::Cpu),
                    ResourceWork::Gpu => {
                        let actual = &gpu_programs[slot];
                        spirv::program::compile_stage(&programs[actual.index].1, stage, actual.requirements, actual.buffers)
                            .map(Emitted::Gpu)
                    }
                    ResourceWork::GpuPageError => Err(errors[slot]),
                }
            });
            match compiled {
                Ok(stages) => {
                    let mut cpu = Vec::with_capacity(batch.cpu_stages);
                    let mut gpu = Vec::with_capacity(batch.gpu_stages);
                    state.result.functions.reserve(function_count);
                    for stage in stages {
                        match stage {
                            Emitted::Root(code) => state.result.root = Some(code),
                            Emitted::Function(code) => state.result.functions.push(code),
                            Emitted::Cpu(stage) => cpu.push(stage),
                            Emitted::Gpu(stage) => gpu.push(stage),
                        }
                    }
                    state.cpu = cpu.into_iter();
                    state.gpu = gpu.into_iter();
                    1
                }
                Err(error) => { state.error = Some(std::io::Error::other(error.to_string())); 0 }
            }
        }

        unsafe extern "C" fn emit_cpu(context: *mut c_void, index: usize, count: usize) {
            let state = unsafe { &mut *context.cast::<Self>() };
            let program = &state.programs[index].1;
            let (layout, stages) = state.cpu.by_ref().take(count)
                .map(|(layout, stage)| (layout, (state.cpu_stage)(stage))).unzip();
            let (requirements, buffers) = crate::ir::dataflow::image_requirements(program);
            let plan = ExecutionPlan::from_program(program, layout, requirements, buffers);
            let image = unsafe { native::ProgramImage::from_compiler_output(plan, stages, Vec::new(), None) };
            state.result.images.push(Image::Cpu(image));
        }

        unsafe extern "C" fn emit_gpu(context: *mut c_void, slot: usize, count: usize) {
            let state = unsafe { &mut *context.cast::<Self>() };
            let actual = &state.gpu_programs[slot];
            let program = &state.programs[actual.index].1;
            let (layout, stages) = state.gpu.by_ref().take(count).unzip();
            let plan = ExecutionPlan::from_program(program, layout, actual.requirements, actual.buffers);
            let image = unsafe { spirv::ProgramImage::from_compiler_output(plan, stages) };
            state.result.images.push(Image::Gpu(image));
        }

        const HOST: ResourceHost = ResourceHost {
            describe: Self::program, prepare_gpu: Self::prepare_gpu, compile: Self::compile,
            emit_cpu: Self::emit_cpu, emit_gpu: Self::emit_gpu,
        };
    }

    pub(super) fn compile_images<'a, C, F>(
        programs: &'a [(Target, Program)],
        body: Option<&'a ValueCode>,
        functions: Vec<NativeFunction<'a>>,
        worker: &'a crate::compiler::Worker,
        cpu_stage: F,
    ) -> codec::Result<Emission<C>>
    where F: FnMut(native::StageCode) -> native::StageCode<C> {
        let inputs = EmissionInputs { programs: programs.len(), functions: functions.len(), root: u32::from(body.is_some()) };
        let mut state = ResourceCompiler {
            programs, worker, body, functions, cpu_stage,
            gpu_programs: Vec::new(), gpu_errors: Vec::new(), cpu: Vec::new().into_iter(), gpu: Vec::new().into_iter(),
            result: Emission { root: None, functions: Vec::new(), images: Vec::with_capacity(programs.len()) },
            error: None,
        };
        unsafe { run_emission(inputs, ptr::from_mut(&mut state).cast(), ResourceCompiler::<F, C>::HOST); }
        if let Some(error) = state.error { return Err(error.into()); }
        Ok(state.result)
    }
}

#[cfg(feature = "compiler")]
use compilation::compile_images;

#[cfg(feature = "compiler")]
pub(crate) type FunctionCode = (String, native::NativeCode);

#[cfg(feature = "compiler")]
pub(crate) fn compile_image(
    resources: &crate::application::Resources,
    worker: &crate::compiler::Worker,
) -> codec::Result<Module> {
    let emission = compile_images(&resources.programs, None, Vec::new(), worker, std::convert::identity)?;
    Ok(Module { types: resources.types.clone(), images: emission.images })
}

#[cfg(feature = "compiler")]
pub(crate) fn compile_linked(
    resources: &crate::application::Resources,
    task_types: &[Ty],
    worker: &crate::compiler::Worker,
    mut entry: impl FnMut(native::NativeCode) -> usize,
) -> codec::Result<Vec<u8>> {
    let emission = compile_images(&resources.programs, None, Vec::new(), worker, |stage| stage.map_code(&mut entry))?;
    Ok(image_codec::linked_module_bytes([&resources.types, task_types], &emission.images))
}

#[cfg(feature = "compiler")]
pub(crate) struct UnitCode<'r> {
    pub root: Option<native::NativeCode>,
    pub functions: Vec<FunctionCode>,
    pub resources: Option<(&'r crate::application::Resources, Vec<u8>)>,
}

#[cfg(feature = "compiler")]
pub(crate) fn compile_unit<'a, 'r: 'a>(
    resources: Option<&'r crate::application::Resources>,
    task_types: &[Ty],
    body: Option<&'a ValueCode>,
    functions: Vec<crate::application::NativeFunction<'a>>,
    worker: &'a crate::compiler::Worker,
    mut entry: impl FnMut(native::NativeCode) -> usize,
) -> codec::Result<UnitCode<'r>> {
    let programs = resources.map_or(&[][..], |resources| resources.programs.as_slice());
    let emission = compile_images(programs, body, functions, worker, |stage| stage.map_code(&mut entry))?;
    let resources = resources.map(|resources| {
        (resources, image_codec::linked_module_bytes([&resources.types, task_types], &emission.images))
    });
    Ok(UnitCode { root: emission.root, functions: emission.functions, resources })
}

pub(crate) fn compiler_output<T: Encode>(value: &T) -> Vec<u8> {
    let mut writer = Writer::new(ABI.to_vec());
    value.encode(&mut writer);
    writer.0
}
unsafe extern "C" {
    #[link_name = "bootstrap.gpu_plugin::load_gpu_program"]
    fn load_gpu_program(
        path: crate::file_bytes::UnitSpan,
        context: *mut std::ffi::c_void,
        decode: unsafe extern "C" fn(*mut std::ffi::c_void, *const u8, usize) -> u32,
    ) -> crate::file_bytes::PluginInputIssue;
}

struct GpuEntry<'a> {
    name: &'a str,
    image: Option<spirv::ProgramImage<TemplateProgram>>,
    error: Option<std::io::Error>,
}

unsafe extern "C" fn read_program(context: *mut std::ffi::c_void, bytes: *const u8, length: usize) -> u32 {
    let entry = unsafe { &mut *context.cast::<GpuEntry<'_>>() };
    let bytes = unsafe { std::slice::from_raw_parts(bytes, length) };
    let image = match unsafe { read_gpu_library(bytes) } {
        Ok(image) => image,
        Err(error) => {
            entry.error = Some(error);
            return 2;
        }
    };
    if image.program().interface.name() != entry.name {
        return 0;
    }
    entry.image = Some(image);
    1
}

/// Loads a GPU program from a .bll or the explicitly selected plugin description.
///
/// # Safety
/// The selected package and its executable image must be trusted as native code.
pub unsafe fn load_gpu_input(
    path: &std::path::Path,
    name: &str,
) -> std::io::Result<spirv::ProgramImage<crate::ExecutableProgram>> {
    use crate::file_bytes::{UnitSpan, host_path};
    use std::io::{Error, ErrorKind};

    let native_path = host_path(path)?;
    let mut entry = GpuEntry { name, image: None, error: None };
    let issue = unsafe {
        load_gpu_program(UnitSpan::terminated(&native_path), std::ptr::from_mut(&mut entry).cast(), read_program)
    };
    match issue.kind {
        2 => return Err(Error::other(format!("B file buffer error {}", issue.detail))),
        17 => return Err(Error::new(ErrorKind::NotFound, format!("Plugin does not export GPU program {name}"))),
        18 => return Err(Error::new(ErrorKind::InvalidData, format!("More than one GPU program declares {name}"))),
        20 => return Err(entry.error.unwrap()),
        21 => return Err(Error::new(ErrorKind::InvalidInput, "GPU 装载需要 .bll 或 .blplugin")),
        22 => return Err(Error::new(ErrorKind::NotFound, format!("GPU 库没有入口 {name}"))),
        _ => issue.into_result(path)?,
    }
    entry.image.unwrap().into_executable()
}

/// Loads a selected entry from a trusted, GPU-only Blink execution library.
///
/// # Safety
/// The bytes must come from the Blink compiler and preserve its code, resource layout,
/// and binding contracts. Treat executable libraries as native code.
pub unsafe fn gpu_library_entry(
    bytes: &[u8], name: &str,
) -> std::io::Result<spirv::ProgramImage<crate::ExecutableProgram>> {
    unsafe { read_gpu_library(bytes) }?.executable(name)
}

/// # Safety
/// The image must be a compiler-produced GPU library trusted by the caller.
#[doc(hidden)]
pub unsafe fn read_gpu_library(bytes: &[u8]) -> std::io::Result<spirv::ProgramImage<TemplateProgram>> {
    decode_compiler_output(bytes)
        .map_err(|error| std::io::Error::new(std::io::ErrorKind::InvalidData, error.to_string()))
}

impl spirv::ProgramImage<TemplateProgram> {
    #[doc(hidden)]
    pub fn executable(self, name: &str) -> std::io::Result<spirv::ProgramImage<crate::ExecutableProgram>> {
        use std::io::{Error, ErrorKind};
        if self.program().interface.name() != name {
            return Err(Error::new(ErrorKind::NotFound, format!("GPU 库没有入口 {name}")));
        }
        self.into_executable()
    }

    fn into_executable(self) -> std::io::Result<spirv::ProgramImage<crate::ExecutableProgram>> {
        if self.program().requires_bindings() {
            return Err(std::io::Error::new(std::io::ErrorKind::InvalidInput, "GPU 程序需要前置条件和原生绑定"));
        }
        // The standalone entry has no preconditions to carry into the runtime.
        Ok(unsafe { self.with_entry_type() })
    }
}

fn resource_payload(bytes: &[u8]) -> codec::Result<&[u8]> {
    bytes.strip_prefix(ABI).ok_or_else(|| "不支持的模块资源 ABI".into())
}
fn decode_compiler_output<T: Decode>(bytes: &[u8]) -> codec::Result<T> {
    T::from_bytes(resource_payload(bytes)?)
}
impl ExecutionPlan {
    pub(crate) fn compiler_output_bytes(&self) -> Vec<u8> { compiler_output(self) }
    /// 恢复同一编译产物的执行布局；代码由所属原生对象交接。
    ///
    /// # Safety
    /// bytes必须是本资源ABI的实际布局，与所绑定代码的类型、访问、阶段及入口类别完全一致。
    #[doc(hidden)]
    pub unsafe fn from_compiler_output_bytes(bytes: &[u8]) -> std::io::Result<Self> {
        decode_compiler_output(bytes).map_err(|error|
            std::io::Error::new(std::io::ErrorKind::InvalidData, error.to_string()))
    }
}
/// # Safety
/// bytes 必须是此资源 ABI 的实际编译产物，原机器码、布局、访问与前缀合同未被伪造。
/// 资源 ABI 不使用生成它的 Rust 容器布局或编译器源码身份。
pub unsafe fn from_compiler_output(bytes: &[u8]) -> codec::Result<Module> {
    decode_compiler_output(bytes)
}

/// 解码原模块工厂的布局和代码索引，供最终执行入口绑定同次链接的代码表。
///
/// # Safety
/// bytes必须来自可信模块工厂；绑定时使用该工厂同次链接的代码表。
#[doc(hidden)]
pub unsafe fn decode_linked_module(bytes: &[u8]) -> codec::Result<Module<usize>> {
    decode_compiler_output(bytes)
}

/// 按原工厂顺序将类型追加到构造中的目录，并交接每幅已解码的程序映像。
/// 解码失败优先于装入失败。调用者持有构造中的值，并在失败时释放它们。
///
/// # Safety
/// bytes必须来自可信模块工厂；绑定时使用该工厂同次链接的代码表。
#[doc(hidden)]
pub unsafe fn decode_linked_module_into<E>(
    bytes: &[u8],
    types: &mut Vec<Ty>,
    mut bind: impl FnMut(Image<TemplateProgram, usize>) -> Result<(), E>,
) -> codec::Result<Result<(), E>> {
    let mut reader = codec::Reader::new(resource_payload(bytes)?);
    let mut binding = Ok(());
    image_codec::read_linked_module(&mut reader, types, |image| {
        if binding.is_ok() {
            binding = bind(image);
        }
    })?;
    reader.finish()?;
    Ok(binding)
}

/// 解码同一原生程序的布局和已链接代码索引。
///
/// # Safety
/// bytes必须来自可信原生编译产物的同一P入口，绑定时使用同次链接的代码表。
#[doc(hidden)]
pub unsafe fn decode_linked_program<P>(bytes: &[u8]) -> std::io::Result<native::ProgramImage<P, usize>> {
    decode_compiler_output(bytes).map_err(|error|
        std::io::Error::new(std::io::ErrorKind::InvalidData, error.to_string()))
}

/// 恢复所属原生模块的静态布局并绑定同次链接的CPU入口；不分配代码VM。
///
/// # Safety
/// bytes与code必须来自同一可信模块工厂，索引对应原范围ABI；所属模块及依赖
/// 必须保持到最后CPU工作和程序消费者结束。地址表不转移代码所有权。
#[doc(hidden)]
pub unsafe fn from_linked_compiler_output(bytes: &[u8], code: &[*const u8]) -> codec::Result<Module<*const u8>> {
    let module = unsafe { decode_linked_module(bytes) }?;
    let images = module.images.into_iter().map(|image| match image {
        Image::Cpu(image) => Image::Cpu(image.map_code(&mut |index| code[index])),
        Image::Gpu(image) => Image::Gpu(image),
    }).collect();
    Ok(Module { types: module.types, images })
}

macro_rules! image_output {
    ($backend:ident) => {
        impl<P> $backend::ProgramImage<P> {
            pub fn compiler_output_bytes(&self) -> Vec<u8> { compiler_output(self) }
            /// 从同一P入口的本版本编译产物恢复映像，不改变入口类别。
            ///
            /// # Safety
            /// bytes必须来自此ABI的同一P入口，代码、布局、访问、目标与前缀合同完整未改。
            /// 不得用宿主输入或另一个入口类别伪造已编译程序。
            #[doc(hidden)]
            pub unsafe fn from_compiler_output_bytes(bytes: &[u8]) -> std::io::Result<Self> {
                decode_compiler_output(bytes).map_err(|error|
                    std::io::Error::new(std::io::ErrorKind::InvalidData, error.to_string()))
            }
        }
    };
}
image_output!(native);
image_output!(spirv);
// Observation ranges belong to the compiler result, not the deployed execution ABI.
impl<P> native::ProgramImage<P,*const u8>{
    /// # Safety
    /// bytes与code来自同一次原生编译及链接，索引、入口类别和完整资源目录一致；
    /// 原模块与依赖保持到最后真实代码及资源消费者完成。
    pub unsafe fn from_linked_compiler_output_bytes(bytes:&[u8],code:&[*const u8])->std::io::Result<Self>{
        let image = unsafe { decode_linked_program::<P>(bytes) }?;
        Ok(image.map_code(&mut |index|code[index]))
    }
}

// Physical construction for the original public contract wire.
crate::codec::contracts::codec!(crate::ast::TextureDimension);

const _: () = {
    use crate::codec::ReadStatus;
    use crate::codec::contracts::{self, Native, Read as ReadCallback, Slot};
    #[repr(C)]
    struct Reader {
        d2: ReadCallback,
        d3: ReadCallback,
    }
    unsafe extern "C" fn build_d2(_context: Slot, destination: Slot) -> ReadStatus {
        unsafe {
            *destination.cast::<crate::ast::TextureDimension>() = crate::ast::TextureDimension::D2;
        }
        ReadStatus::Success
    }
    unsafe extern "C" fn build_d3(_context: Slot, destination: Slot) -> ReadStatus {
        unsafe {
            *destination.cast::<crate::ast::TextureDimension>() = crate::ast::TextureDimension::D3;
        }
        ReadStatus::Success
    }
    unsafe extern "C" {
        #[link_name = "codec.value_format::contract_read_texture_dimension"]
        fn read(
            input: contracts::Bytes,
            position: *mut usize,
            context: Slot,
            output: Slot,
            host: Reader,
        ) -> ReadStatus;
    }
    impl Native for crate::ast::TextureDimension {
        fn empty() -> Self {
            Self::D2
        }
        unsafe fn write(&self, destination: Slot) {
            match self {
                Self::D2 => {
                    unsafe extern "C" {
                        #[link_name = "codec.value_format::contract_write_texture_dimension_d2"]
                        fn write(
                            output: Slot,
                            append: unsafe extern "C" fn(Slot, *const u8, usize),
                        );
                    }
                    unsafe { write(destination, contracts::append) }
                }
                Self::D3 => {
                    unsafe extern "C" {
                        #[link_name = "codec.value_format::contract_write_texture_dimension_d3"]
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
                        d2: build_d2,
                        d3: build_d3,
                    },
                )
            }
        }
    }
};

crate::codec::contracts::codec!(crate::ast::TextureFormat);

const _: () = {
    use crate::codec::ReadStatus;
    use crate::codec::contracts::{self, Native, Read as ReadCallback, Slot};
    #[repr(C)]
    struct Reader {
        rgba32float: ReadCallback,
        rgba8unorm: ReadCallback,
        rgba8srgb: ReadCallback,
        r8unorm: ReadCallback,
        rg16unorm: ReadCallback,
        rgb10a2unorm: ReadCallback,
        r11g11b10float: ReadCallback,
        r16float: ReadCallback,
    }
    unsafe extern "C" fn build_rgba32float(_context: Slot, destination: Slot) -> ReadStatus {
        unsafe {
            *destination.cast::<crate::ast::TextureFormat>() =
                crate::ast::TextureFormat::Rgba32Float;
        }
        ReadStatus::Success
    }
    unsafe extern "C" fn build_rgba8unorm(_context: Slot, destination: Slot) -> ReadStatus {
        unsafe {
            *destination.cast::<crate::ast::TextureFormat>() =
                crate::ast::TextureFormat::Rgba8Unorm;
        }
        ReadStatus::Success
    }
    unsafe extern "C" fn build_rgba8srgb(_context: Slot, destination: Slot) -> ReadStatus {
        unsafe {
            *destination.cast::<crate::ast::TextureFormat>() = crate::ast::TextureFormat::Rgba8Srgb;
        }
        ReadStatus::Success
    }
    unsafe extern "C" fn build_r8unorm(_context: Slot, destination: Slot) -> ReadStatus {
        unsafe {
            *destination.cast::<crate::ast::TextureFormat>() = crate::ast::TextureFormat::R8Unorm;
        }
        ReadStatus::Success
    }
    unsafe extern "C" fn build_rg16unorm(_context: Slot, destination: Slot) -> ReadStatus {
        unsafe {
            *destination.cast::<crate::ast::TextureFormat>() = crate::ast::TextureFormat::Rg16Unorm;
        }
        ReadStatus::Success
    }
    unsafe extern "C" fn build_rgb10a2unorm(_context: Slot, destination: Slot) -> ReadStatus {
        unsafe {
            *destination.cast::<crate::ast::TextureFormat>() =
                crate::ast::TextureFormat::Rgb10A2Unorm;
        }
        ReadStatus::Success
    }
    unsafe extern "C" fn build_r11g11b10float(_context: Slot, destination: Slot) -> ReadStatus {
        unsafe {
            *destination.cast::<crate::ast::TextureFormat>() =
                crate::ast::TextureFormat::R11G11B10Float;
        }
        ReadStatus::Success
    }
    unsafe extern "C" fn build_r16float(_context: Slot, destination: Slot) -> ReadStatus {
        unsafe {
            *destination.cast::<crate::ast::TextureFormat>() =
                crate::ast::TextureFormat::R16Float;
        }
        ReadStatus::Success
    }
    unsafe extern "C" {
        #[link_name = "codec.value_format::contract_read_texture_format"]
        fn read(
            input: contracts::Bytes,
            position: *mut usize,
            context: Slot,
            output: Slot,
            host: Reader,
        ) -> ReadStatus;
    }
    impl Native for crate::ast::TextureFormat {
        fn empty() -> Self {
            Self::Rgba32Float
        }
        unsafe fn write(&self, destination: Slot) {
            match self {
                Self::Rgba32Float => {
                    unsafe extern "C" {
                        #[link_name = "codec.value_format::contract_write_texture_format_rgba32float"]
                        fn write(
                            output: Slot,
                            append: unsafe extern "C" fn(Slot, *const u8, usize),
                        );
                    }
                    unsafe { write(destination, contracts::append) }
                }
                Self::Rgba8Unorm => {
                    unsafe extern "C" {
                        #[link_name = "codec.value_format::contract_write_texture_format_rgba8unorm"]
                        fn write(
                            output: Slot,
                            append: unsafe extern "C" fn(Slot, *const u8, usize),
                        );
                    }
                    unsafe { write(destination, contracts::append) }
                }
                Self::Rgba8Srgb => {
                    unsafe extern "C" {
                        #[link_name = "codec.value_format::contract_write_texture_format_rgba8srgb"]
                        fn write(
                            output: Slot,
                            append: unsafe extern "C" fn(Slot, *const u8, usize),
                        );
                    }
                    unsafe { write(destination, contracts::append) }
                }
                Self::R8Unorm => {
                    unsafe extern "C" {
                        #[link_name = "codec.value_format::contract_write_texture_format_r8unorm"]
                        fn write(
                            output: Slot,
                            append: unsafe extern "C" fn(Slot, *const u8, usize),
                        );
                    }
                    unsafe { write(destination, contracts::append) }
                }
                Self::Rg16Unorm => {
                    unsafe extern "C" {
                        #[link_name = "codec.value_format::contract_write_texture_format_rg16unorm"]
                        fn write(
                            output: Slot,
                            append: unsafe extern "C" fn(Slot, *const u8, usize),
                        );
                    }
                    unsafe { write(destination, contracts::append) }
                }
                Self::Rgb10A2Unorm => {
                    unsafe extern "C" {
                        #[link_name = "codec.value_format::contract_write_texture_format_rgb10a2unorm"]
                        fn write(
                            output: Slot,
                            append: unsafe extern "C" fn(Slot, *const u8, usize),
                        );
                    }
                    unsafe { write(destination, contracts::append) }
                }
                Self::R11G11B10Float => {
                    unsafe extern "C" {
                        #[link_name = "codec.value_format::contract_write_texture_format_r11g11b10float"]
                        fn write(
                            output: Slot,
                            append: unsafe extern "C" fn(Slot, *const u8, usize),
                        );
                    }
                    unsafe { write(destination, contracts::append) }
                }
                Self::R16Float => {
                    unsafe extern "C" {
                        #[link_name = "codec.value_format::contract_write_texture_format_r16float"]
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
                        rgba32float: build_rgba32float,
                        rgba8unorm: build_rgba8unorm,
                        rgba8srgb: build_rgba8srgb,
                        r8unorm: build_r8unorm,
                        rg16unorm: build_rg16unorm,
                        rgb10a2unorm: build_rgb10a2unorm,
                        r11g11b10float: build_r11g11b10float,
                        r16float: build_r16float,
                    },
                )
            }
        }
    }
};

crate::codec::contracts::codec!(TextureBinding);

const _: () = {
    use crate::codec::ReadStatus;
    use crate::codec::contracts::{
        self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
    };
    use crate::ir::TextureBindingKind;

    impl Native for TextureBindingKind {
        fn empty() -> Self {
            Self::Sampled2D
        }

        unsafe fn write(&self, output: Slot) {
            unsafe { <u32 as Native>::write(&(*self as u32), output) };
        }

        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            let mut tag = 0;
            let status = unsafe { <u32 as Native>::read(context, &mut tag) };
            if status != ReadStatus::Success {
                return status;
            }
            *output = match tag {
                2 => Self::Sampled2D,
                3 => Self::Sampled3D,
                4 => Self::Storage2D,
                _ => return ReadStatus::ContractTextureDimension,
            };
            ReadStatus::Success
        }
    }
    #[repr(C)]
    struct Fields {
        name: Slot,
        count: Slot,
        kind: Slot,
        format: Slot,
    }
    #[repr(C)]
    struct Writer {
        name: WriteCallback,
        count: WriteCallback,
        kind: WriteCallback,
        format: WriteCallback,
    }
    #[repr(C)]
    struct Reader {
        name: ReadCallback,
        count: ReadCallback,
        kind: ReadCallback,
        format: ReadCallback,
    }
    unsafe extern "C" {
        #[link_name = "codec.value_format::contract_write_texture_binding"]
        fn write(output: Slot, fields: Fields, host: Writer);
        #[link_name = "codec.value_format::contract_read_texture_binding"]
        fn read(context: Slot, fields: Fields, host: Reader) -> ReadStatus;
    }
    impl Native for TextureBinding {
        fn empty() -> Self {
            Self {
                name: <String as Native>::empty(),
                count: <Option<u32> as Native>::empty(),
                kind: <TextureBindingKind as Native>::empty(),
                format: <Option<crate::ast::TextureFormat> as Native>::empty(),
            }
        }
        unsafe fn write(&self, output: Slot) {
            unsafe {
                write(
                    output,
                    Fields {
                        name: contracts::address(&self.name).cast_mut(),
                        count: contracts::address(&self.count).cast_mut(),
                        kind: contracts::address(&self.kind).cast_mut(),
                        format: contracts::address(&self.format).cast_mut(),
                    },
                    Writer {
                        name: contracts::write_value::<String>,
                        count: contracts::write_value::<Option<u32>>,
                        kind: contracts::write_value::<TextureBindingKind>,
                        format: contracts::write_value::<Option<crate::ast::TextureFormat>>,
                    },
                )
            }
        }
        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            let status = unsafe {
                read(
                    context,
                    Fields {
                        name: contracts::slot(&mut output.name),
                        count: contracts::slot(&mut output.count),
                        kind: contracts::slot(&mut output.kind),
                        format: contracts::slot(&mut output.format),
                    },
                    Reader {
                        name: contracts::read_value::<String>,
                        count: contracts::read_value::<Option<u32>>,
                        kind: contracts::read_value::<TextureBindingKind>,
                        format: contracts::read_value::<Option<crate::ast::TextureFormat>>,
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

crate::codec::contracts::codec!(PrefixCount);

const _: () = {
    use crate::codec::ReadStatus;
    use crate::codec::contracts::{
        self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
    };
    #[repr(C)]
    struct Fields {
        binding: Slot,
        word: Slot,
    }
    #[repr(C)]
    struct Writer {
        binding: WriteCallback,
        word: WriteCallback,
    }
    #[repr(C)]
    struct Reader {
        binding: ReadCallback,
        word: ReadCallback,
    }
    unsafe extern "C" {
        #[link_name = "codec.value_format::contract_write_prefix_count"]
        fn write(output: Slot, fields: Fields, host: Writer);
        #[link_name = "codec.value_format::contract_read_prefix_count"]
        fn read(context: Slot, fields: Fields, host: Reader) -> ReadStatus;
    }
    impl Native for PrefixCount {
        fn empty() -> Self {
            Self {
                binding: <usize as Native>::empty(),
                word: <u32 as Native>::empty(),
            }
        }
        unsafe fn write(&self, output: Slot) {
            unsafe {
                write(
                    output,
                    Fields {
                        binding: contracts::address(&self.binding).cast_mut(),
                        word: contracts::address(&self.word).cast_mut(),
                    },
                    Writer {
                        binding: contracts::write_value::<usize>,
                        word: contracts::write_value::<u32>,
                    },
                )
            }
        }
        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            let status = unsafe {
                read(
                    context,
                    Fields {
                        binding: contracts::slot(&mut output.binding),
                        word: contracts::slot(&mut output.word),
                    },
                    Reader {
                        binding: contracts::read_value::<usize>,
                        word: contracts::read_value::<u32>,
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

crate::codec::contracts::codec!(PrefixRelation);

const _: () = {
    use crate::codec::ReadStatus;
    use crate::codec::contracts::{
        self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
    };
    #[repr(C)]
    struct Fields {
        domain: Slot,
        domain_region: Slot,
        count: Slot,
    }
    #[repr(C)]
    struct Writer {
        domain: WriteCallback,
        domain_region: WriteCallback,
        count: WriteCallback,
    }
    #[repr(C)]
    struct Reader {
        domain: ReadCallback,
        domain_region: ReadCallback,
        count: ReadCallback,
    }
    unsafe extern "C" {
        #[link_name = "codec.value_format::contract_write_prefix_relation"]
        fn write(output: Slot, fields: Fields, host: Writer);
        #[link_name = "codec.value_format::contract_read_prefix_relation"]
        fn read(context: Slot, fields: Fields, host: Reader) -> ReadStatus;
    }
    impl Native for PrefixRelation {
        fn empty() -> Self {
            Self {
                domain: <usize as Native>::empty(),
                domain_region: <Option<(u32, u32)> as Native>::empty(),
                count: <PrefixCount as Native>::empty(),
            }
        }
        unsafe fn write(&self, output: Slot) {
            unsafe {
                write(
                    output,
                    Fields {
                        domain: contracts::address(&self.domain).cast_mut(),
                        domain_region: contracts::address(&self.domain_region).cast_mut(),
                        count: contracts::address(&self.count).cast_mut(),
                    },
                    Writer {
                        domain: contracts::write_value::<usize>,
                        domain_region: contracts::write_value::<Option<(u32, u32)>>,
                        count: contracts::write_value::<PrefixCount>,
                    },
                )
            }
        }
        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            let status = unsafe {
                read(
                    context,
                    Fields {
                        domain: contracts::slot(&mut output.domain),
                        domain_region: contracts::slot(&mut output.domain_region),
                        count: contracts::slot(&mut output.count),
                    },
                    Reader {
                        domain: contracts::read_value::<usize>,
                        domain_region: contracts::read_value::<Option<(u32, u32)>>,
                        count: contracts::read_value::<PrefixCount>,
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

crate::codec::contracts::codec!(ElementRange);

const _: () = {
    use crate::codec::ReadStatus;
    use crate::codec::contracts::{
        self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
    };
    #[repr(C)]
    struct Fields {
        binding: Slot,
        offset: Slot,
        scalar: Slot,
        intervals: Slot,
        known_bits: Slot,
    }
    #[repr(C)]
    struct Writer {
        binding: WriteCallback,
        offset: WriteCallback,
        scalar: WriteCallback,
        intervals: WriteCallback,
        known_bits: WriteCallback,
    }
    #[repr(C)]
    struct Reader {
        binding: ReadCallback,
        offset: ReadCallback,
        scalar: ReadCallback,
        intervals: ReadCallback,
        known_bits: ReadCallback,
    }
    unsafe extern "C" {
        #[link_name = "codec.value_format::contract_write_element_range"]
        fn write(output: Slot, fields: Fields, host: Writer);
        #[link_name = "codec.value_format::contract_read_element_range"]
        fn read(context: Slot, fields: Fields, host: Reader) -> ReadStatus;
    }
    impl Native for ElementRange {
        fn empty() -> Self {
            Self {
                binding: <usize as Native>::empty(),
                offset: <u32 as Native>::empty(),
                scalar: <Scalar as Native>::empty(),
                intervals: <Vec<(Bits, Bits)> as Native>::empty(),
                known_bits: <(Bits, Bits) as Native>::empty(),
            }
        }
        unsafe fn write(&self, output: Slot) {
            unsafe {
                write(
                    output,
                    Fields {
                        binding: contracts::address(&self.binding).cast_mut(),
                        offset: contracts::address(&self.offset).cast_mut(),
                        scalar: contracts::address(&self.scalar).cast_mut(),
                        intervals: contracts::address(&self.intervals).cast_mut(),
                        known_bits: contracts::address(&self.known_bits).cast_mut(),
                    },
                    Writer {
                        binding: contracts::write_value::<usize>,
                        offset: contracts::write_value::<u32>,
                        scalar: contracts::write_value::<Scalar>,
                        intervals: contracts::write_value::<Vec<(Bits, Bits)>>,
                        known_bits: contracts::write_value::<(Bits, Bits)>,
                    },
                )
            }
        }
        unsafe fn read(context: Slot, output: &mut Self) -> ReadStatus {
            let status = unsafe {
                read(
                    context,
                    Fields {
                        binding: contracts::slot(&mut output.binding),
                        offset: contracts::slot(&mut output.offset),
                        scalar: contracts::slot(&mut output.scalar),
                        intervals: contracts::slot(&mut output.intervals),
                        known_bits: contracts::slot(&mut output.known_bits),
                    },
                    Reader {
                        binding: contracts::read_value::<usize>,
                        offset: contracts::read_value::<u32>,
                        scalar: contracts::read_value::<Scalar>,
                        intervals: contracts::read_value::<Vec<(Bits, Bits)>>,
                        known_bits: contracts::read_value::<(Bits, Bits)>,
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

crate::codec::contracts::codec!(ElementFact);

const _: () = {
    use crate::codec::ReadStatus;
    use crate::codec::contracts::{
        self, Native, Read as ReadCallback, Slot, Write as WriteCallback,
    };
    #[repr(C)]
    struct Reader {
        range: ReadCallback,
        index: ReadCallback,
    }
    unsafe extern "C" fn build_range(context: Slot, destination: Slot) -> ReadStatus {
        let mut range = <ElementRange as Native>::empty();
        #[repr(C)]
        struct Fields {
            range: Slot,
        }
        #[repr(C)]
        struct Host {
            range: ReadCallback,
        }
        unsafe extern "C" {
            #[link_name = "codec.value_format::contract_read_element_fact_range"]
            fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
        }
        let status = unsafe {
            payload(
                context,
                Fields {
                    range: contracts::slot(&mut range),
                },
                Host {
                    range: contracts::read_value::<ElementRange>,
                },
            )
        };
        if status != ReadStatus::Success {
            return status;
        }
        unsafe {
            *destination.cast::<ElementFact>() = ElementFact::Range(range);
        }
        ReadStatus::Success
    }
    unsafe extern "C" fn build_index(context: Slot, destination: Slot) -> ReadStatus {
        let mut binding = <usize as Native>::empty();
        let mut offset = <u32 as Native>::empty();
        let mut target = <usize as Native>::empty();
        #[repr(C)]
        struct Fields {
            binding: Slot,
            offset: Slot,
            target: Slot,
        }
        #[repr(C)]
        struct Host {
            binding: ReadCallback,
            offset: ReadCallback,
            target: ReadCallback,
        }
        unsafe extern "C" {
            #[link_name = "codec.value_format::contract_read_element_fact_index"]
            fn payload(context: Slot, fields: Fields, host: Host) -> ReadStatus;
        }
        let status = unsafe {
            payload(
                context,
                Fields {
                    binding: contracts::slot(&mut binding),
                    offset: contracts::slot(&mut offset),
                    target: contracts::slot(&mut target),
                },
                Host {
                    binding: contracts::read_value::<usize>,
                    offset: contracts::read_value::<u32>,
                    target: contracts::read_value::<usize>,
                },
            )
        };
        if status != ReadStatus::Success {
            return status;
        }
        unsafe {
            *destination.cast::<ElementFact>() = ElementFact::Index {
                binding,
                offset,
                target,
            };
        }
        ReadStatus::Success
    }
    unsafe extern "C" {
        #[link_name = "codec.value_format::contract_read_element_fact"]
        fn read(
            input: contracts::Bytes,
            position: *mut usize,
            context: Slot,
            output: Slot,
            host: Reader,
        ) -> ReadStatus;
    }
    impl Native for ElementFact {
        fn empty() -> Self {
            Self::Index {
                binding: 0,
                offset: 0,
                target: 0,
            }
        }
        unsafe fn write(&self, destination: Slot) {
            match self {
                Self::Range(range) => {
                    #[repr(C)]
                    struct Fields {
                        range: Slot,
                    }
                    #[repr(C)]
                    struct Host {
                        range: WriteCallback,
                    }
                    unsafe extern "C" {
                        #[link_name = "codec.value_format::contract_write_element_fact_range"]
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
                                range: contracts::address(range).cast_mut(),
                            },
                            Host {
                                range: contracts::write_value::<ElementRange>,
                            },
                            contracts::append,
                        )
                    }
                }
                Self::Index {
                    binding,
                    offset,
                    target,
                } => {
                    #[repr(C)]
                    struct Fields {
                        binding: Slot,
                        offset: Slot,
                        target: Slot,
                    }
                    #[repr(C)]
                    struct Host {
                        binding: WriteCallback,
                        offset: WriteCallback,
                        target: WriteCallback,
                    }
                    unsafe extern "C" {
                        #[link_name = "codec.value_format::contract_write_element_fact_index"]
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
                                offset: contracts::address(offset).cast_mut(),
                                target: contracts::address(target).cast_mut(),
                            },
                            Host {
                                binding: contracts::write_value::<usize>,
                                offset: contracts::write_value::<u32>,
                                target: contracts::write_value::<usize>,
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
                        range: build_range,
                        index: build_index,
                    },
                )
            }
        }
    }
};
