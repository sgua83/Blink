//! Windows x64 应用编译为 COFF 目标文件；PE 链接由独立 linker 模块负责。
pub(crate) use crate::resource::RUNTIME_LIBRARY;
use crate::{
    ast::Target,
    ir::{Program, Ty, ValueCode},
    object::{self, Kind, Object},
};
use std::{borrow::Cow, collections::BTreeMap, path::Path, sync::Arc};
mod tasks;
use tasks::prepare_functions;
pub(crate) use tasks::NativeFunction;
pub(crate) mod factory;
pub struct Application {
    pub(crate) compiler: crate::Compiler,
    pub(crate) name: String,
    pub(crate) body: ValueCode,
    pub(crate) functions: Vec<crate::ir::FunctionBody>,
    pub(crate) imports: std::collections::BTreeMap<String, Vec<u8>>,
    pub(crate) resources: Option<Resources>,
}
#[derive(Clone, Debug, Default)]
pub(crate) struct Resources {
    pub types: Vec<Ty>,
    pub programs: Vec<(Target, Program)>,
    pub completions: Vec<Vec<ElementCompletion>>,
    pub task_starts: bool,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct ElementCompletion {
    pub offset: u32,
    pub intervals: Vec<CompletionInterval>,
    pub known_bits: (u64, u64),
    pub limits: Vec<CompletionLimit>,
}
#[repr(C)]
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct CompletionInterval { pub lower: u64, pub upper: u64 }
#[repr(C)]
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct CompletionLimit { pub parameter: usize, pub distance: u32 }
impl Application {
    pub fn name(&self) -> &str {
        &self.name
    }
    pub fn compile(&self) -> Result<Object, Box<dyn std::error::Error>> {
        self.compiler.execute(|worker| self.compile_in(worker).map_err(|error| error.to_string()))
            .map_err(|error| std::io::Error::other(error.to_string()).into())
    }
    pub(crate) fn compile_in(
        &self, worker: &crate::compiler::Worker,
    ) -> object::Result<Object> {
        Unit {
            name: &self.name,
            kind: UnitKind::Application(&self.body),
            functions: &self.functions,
            imports: Cow::Borrowed(&self.imports),
            resources: self.resources.as_ref(),
        }.compile(worker)
    }
    pub fn write_object(&self, path: &Path) -> Result<(), Box<dyn std::error::Error>> {
        self.compile()?.write(path)
    }
}

pub(crate) enum UnitKind<'a> {
    Application(&'a ValueCode),
    Module {
        interface: &'a Arc<str>,
        requirements: &'a Arc<BTreeMap<String, crate::module::Requirement>>,
        exports: &'a crate::module::ContractTable,
    },
}

pub(crate) struct Unit<'a> {
    pub(crate) name: &'a str,
    pub(crate) kind: UnitKind<'a>,
    pub(crate) functions: &'a [crate::ir::FunctionBody],
    pub(crate) imports: Cow<'a, BTreeMap<String, Vec<u8>>>,
    pub(crate) resources: Option<&'a Resources>,
}

impl Unit<'_> {
    pub(crate) fn compile(
        self, worker: &crate::compiler::Worker,
    ) -> object::Result<Object> {
        let mut body = match &self.kind {
            UnitKind::Application(body) => Some(Cow::Borrowed(*body)),
            UnitKind::Module { .. } => None,
        };
        let prefix = resource_prefix(self.name);
        let (ordinary, task_types) = prepare_functions(
            &prefix, body.as_mut(), self.functions, &self.imports, self.resources,
        ).map_err(std::io::Error::other)?;
        let mut resource_code = Vec::new();
        let crate::resource::UnitCode { root: main, mut functions, resources } = crate::resource::compile_unit(
            self.resources, &task_types, body.as_deref(), ordinary, worker, |entry| {
                let index = resource_code.len();
                resource_code.push((factory::range_name(&prefix, index), entry));
                index
            },
        )?;
        let compiled_resources = resources.map(|(resources, image)| {
            compile_resource_factory(&prefix, resources, image, &task_types, main.is_some())
        }).transpose()?;
        let factory_entry_count = resource_code.len();
        functions.extend(resource_code);
        let emitted = match main {
            Some(main) => object::application_code(
                main, functions, factory_entry_count, &self.imports, &prefix, self.name,
            ),
            None => object::module_code(functions, factory_entry_count, &self.imports, &prefix),
        }?;
        let symbol = |name: &str, contract| {
            let (section, value) = emitted.positions[name];
            object::Symbol {
                definition: object::Definition { name: name.into(), section, value, function: true },
                contract,
            }
        };
        let stack_bytes = emitted.stack_bytes;
        let (kind, mut symbols) = match self.kind {
            UnitKind::Application(_) => (Kind::Application { stack_bytes }, vec![symbol("main", Vec::new())]),
            UnitKind::Module { interface, requirements, exports } => (
                Kind::Module { interface: interface.clone(), requirements: requirements.clone(), stack_bytes },
                exports.iter().map(|(name, contract)| symbol(name, contract.get().unwrap().clone())).collect(),
            ),
        };
        symbols.extend(emitted.factory_symbols());
        let (archive, factory) = match compiled_resources {
            Some((archive, factory)) => (Some(archive), Some(factory)),
            None => (None, None),
        };
        let mut object = Object {
            name: self.name.into(), kind, sections: emitted.sections, stack: emitted.stack,
            symbols, imports: self.imports.into_owned(), archive,
        };
        if let Some(factory) = factory {
            factory.emit(&mut object, emitted.factory_entries);
        }
        Ok(object)
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.native_resources::module_prefix"]
    fn module_resource_prefix(name: *const u8, length: usize, output: *mut u8) -> usize;
}
pub(crate) fn resource_prefix(name: &str) -> String {
    let length = unsafe { module_resource_prefix(name.as_ptr(), name.len(), std::ptr::null_mut()) };
    let mut output = Vec::with_capacity(length);
    unsafe {
        module_resource_prefix(name.as_ptr(), name.len(), output.as_mut_ptr());
        output.set_len(length);
        String::from_utf8_unchecked(output)
    }
}
fn compile_resource_factory(
    prefix: &str,
    resources: &Resources,
    image: Vec<u8>,
    task_types: &[Ty],
    root: bool,
) -> object::Result<(object::Archive, factory::ResourceFactory)> {
    let types = u32::try_from(resources.types.len() + task_types.len())?;
    let factory = factory::ResourceFactory::new(
        prefix.to_owned(), types, u32::try_from(resources.programs.len())?, image, false,
    );
    let archive = factory::wrappers(&factory, resources, root, resources.task_starts)?;
    Ok((archive, factory))
}

pub(crate) mod dll {
    use super::{Resources, factory::{ResourceFactory, range_name}, object};
    use crate::{ExecutableProgram, ast::Target, native::NativeCode,
        ir::{layout::{DllLayoutHost, LayoutInterface, Text, invalid_dll_identifier},
            properties::{Host as TypeHost, DATASET_PATH_TYPES}}};
    use std::{ffi::c_void, path::Path, ptr};
    type Result<T> = object::Result<T>;

    #[repr(C)]
    struct ImageBytes {
        bytes: *const u8,
        length: usize,
    }

    impl From<Option<&[u8]>> for ImageBytes {
        fn from(image: Option<&[u8]>) -> Self {
            match image {
                Some(bytes) => Self { bytes: bytes.as_ptr(), length: bytes.len() },
                None => Self { bytes: std::ptr::null(), length: 0 },
            }
        }
    }

    #[repr(C)]
    struct InterfaceInput {
        prefix: Text,
        c_template: Text,
        rust_template: Text,
        datasets: usize,
        uniforms: usize,
        extra_resources: u32,
    }

    #[repr(C)]
    struct InterfaceHost {
        layout: DllLayoutHost,
        program: *const c_void,
        values: LayoutInterface,
        types: TypeHost,
        dataset_flags: *mut u8,
    }

    #[repr(u32)]
    #[allow(dead_code)]
    enum InterfaceStatus { Complete, Resource, Identifier }

    #[repr(C)]
    struct InterfaceResult { uniforms: usize, invalid: Text, status: InterfaceStatus }

    #[repr(u32)]
    #[allow(dead_code)]
    enum DllEntryStatus { Complete, NumberRange, StackRange }

    #[repr(C)]
    struct DllEntryResult { archive: object::EntryArchive, status: DllEntryStatus, coff: object::CoffError }

    #[repr(C)]
    struct CpuProduct { image: ImageBytes, functions: usize, complete: u32 }
    #[repr(C)]
    struct FactoryProduct { range_table: ImageBytes, factory: ImageBytes, functions: usize, complete: u32 }
    #[repr(C)]
    struct GpuProduct { image: ImageBytes, complete: u32 }

    #[repr(C)]
    struct Host {
        interface: InterfaceHost,
        context: *mut c_void,
        resources: *const c_void,
        cpu: unsafe extern "C" fn(*mut c_void) -> CpuProduct,
        build_factory: unsafe extern "C" fn(*mut c_void, *const c_void) -> FactoryProduct,
        gpu: unsafe extern "C" fn(*mut c_void) -> GpuProduct,
        function_name: unsafe extern "C" fn(*const c_void, usize) -> Text,
        export_name: unsafe extern "C" fn(*mut c_void, Text),
    }

    #[repr(C)]
    struct Product { interface: InterfaceResult, entry: DllEntryResult, factory_entries: usize }

    unsafe extern "C" {
        #[link_name = "bootstrap.dll_output::compile_product"]
        fn compile_product(input: InterfaceInput, target: Target, host: Host) -> Product;
    }

    struct Outputs<'a> {
        worker: &'a crate::compiler::Worker,
        program: &'a ExecutableProgram,
        prefix: &'a str,
        functions: Vec<(String, NativeCode)>,
        resources: Option<ResourceFactory>,
        cpu: Vec<u8>,
        gpu: Vec<u8>,
        exports: Vec<String>,
        error: Option<Box<dyn std::error::Error>>,
    }

    impl Outputs<'_> {
        fn enter_function(&mut self, name: Option<&str>, code: NativeCode) -> usize {
            let index = self.functions.len();
            let name = name.map(str::to_owned).unwrap_or_else(|| range_name(self.prefix, index));
            self.functions.push((name, code));
            index
        }

        unsafe extern "C" fn cpu(context: *mut c_void) -> CpuProduct {
            let outputs = unsafe { &mut *context.cast::<Self>() };
            let root = crate::native::program::compile_linked(outputs.worker, outputs.program,
                |name, code| outputs.enter_function(name, code));
            let complete = match root {
                Ok(image) => { outputs.cpu = crate::resource::compiler_output(&image); true }
                Err(error) => { outputs.error = Some(std::io::Error::other(error).into()); false }
            };
            CpuProduct { image: Some(outputs.cpu.as_slice()).into(), functions: outputs.functions.len(), complete: u32::from(complete) }
        }

        fn resource_image(&mut self, resources: &Resources) -> Result<ResourceFactory> {
            let image = crate::resource::compile_linked(resources, &[], self.worker,
                |code| self.enter_function(None, code))
                .map_err(|error| std::io::Error::other(error.to_string()))?;
            Ok(ResourceFactory::new(super::resource_prefix(self.program.name()),
                resources.types.len().try_into()?, resources.programs.len().try_into()?, image, true))
        }

        unsafe extern "C" fn build_factory(context: *mut c_void, resources: *const c_void) -> FactoryProduct {
            let outputs = unsafe { &mut *context.cast::<Self>() };
            let complete = match outputs.resource_image(unsafe { &*resources.cast::<Resources>() }) {
                Ok(factory) => { outputs.resources = Some(factory); true }
                Err(error) => { outputs.error = Some(error); false }
            };
            let range_table = outputs.resources.as_ref().and_then(ResourceFactory::range_table);
            let factory = outputs.resources.as_ref().map(ResourceFactory::symbol);
            FactoryProduct { range_table: range_table.map(str::as_bytes).into(),
                factory: factory.map(str::as_bytes).into(), functions: outputs.functions.len(), complete: u32::from(complete) }
        }

        unsafe extern "C" fn gpu(context: *mut c_void) -> GpuProduct {
            let outputs = unsafe { &mut *context.cast::<Self>() };
            let complete = match crate::spirv::program::compile_in(outputs.worker, outputs.program) {
                Ok(image) => { outputs.gpu = image.compiler_output_bytes(); true }
                Err(error) => { outputs.error = Some(std::io::Error::other(error).into()); false }
            };
            GpuProduct { image: Some(outputs.gpu.as_slice()).into(), complete: u32::from(complete) }
        }

        unsafe extern "C" fn function_name(context: *const c_void, index: usize) -> Text {
            let outputs = unsafe { &*context.cast::<Self>() };
            outputs.functions[index].0.as_str().into()
        }

        unsafe extern "C" fn export_name(context: *mut c_void, name: Text) {
            let outputs = unsafe { &mut *context.cast::<Self>() };
            outputs.exports.push(unsafe { name.as_str() }.to_owned());
        }
    }

    /// 编译算法DLL的CPU代码节、GPU映像、执行框架静态库及C/Rust接口。
    pub fn compile_object(program: &ExecutableProgram, prefix: &str) -> Result<crate::object::Object> {
        crate::Compiler::available()?.compile_dll(program, prefix)
    }
    impl crate::Compiler {
        pub fn compile_dll(&self, program: &ExecutableProgram, prefix: &str) -> Result<crate::object::Object> {
            self.execute(|worker| compile_in(worker, program, prefix).map_err(|error| error.to_string()))
                .map_err(|error| std::io::Error::other(error.to_string()).into())
        }
    }
    pub(crate) fn compile_in(worker: &crate::compiler::Worker, program: &ExecutableProgram, prefix: &str)
        -> Result<object::Object> {
        let input = InterfaceInput {
            prefix: prefix.into(), c_template: include_str!("dll/header.h.in").into(),
            rust_template: include_str!("dll/binding.rs.in").into(),
            datasets: program.buffers().len(), uniforms: program.uniforms().len(),
            extra_resources: u32::from(!program.accelerations().is_empty() || !program.textures().is_empty()),
        };
        let mut header = String::new();
        let mut binding = String::new();
        let mut dataset_flags = vec![0; input.datasets];
        let ir: &crate::ir::Program = program;
        let mut outputs = Outputs { worker, program, prefix, functions: Vec::new(), resources: None,
            cpu: Vec::new(), gpu: Vec::new(), exports: Vec::new(), error: None };
        let product = unsafe { compile_product(input, program.target(), Host {
            interface: InterfaceHost { layout: DllLayoutHost::new(&mut header, &mut binding),
                program: ptr::from_ref(&ir).cast(), values: LayoutInterface::for_program::<crate::ir::Program>(),
                types: DATASET_PATH_TYPES, dataset_flags: dataset_flags.as_mut_ptr() },
            context: ptr::from_mut(&mut outputs).cast(),
            resources: program.resources.as_ref().map_or(ptr::null(), |value| ptr::from_ref(value).cast()),
            cpu: Outputs::cpu, build_factory: Outputs::build_factory, gpu: Outputs::gpu,
            function_name: Outputs::function_name, export_name: Outputs::export_name,
        }) };
        match product.interface.status {
            InterfaceStatus::Complete => {}
            InterfaceStatus::Resource => return Err("DLL 数据接口目前支持纯值 dataset 与 uniform；view、纹理和加速结构需要原生 Rust 资源 API".into()),
            InterfaceStatus::Identifier => return Err(invalid_dll_identifier(unsafe { product.interface.invalid.as_str() })),
        }
        if let Some(error) = outputs.error { return Err(error); }
        match product.entry.status {
            DllEntryStatus::Complete => {}
            DllEntryStatus::NumberRange => return Err("out of range integral type conversion attempted".into()),
            DllEntryStatus::StackRange => return Err("算法 DLL 宿主入口超出 Windows x64 栈位移或代码范围".into()),
        }
        product.entry.coff.check()?;
        let imports = program.imports.clone();
        let emitted = object::module_code(outputs.functions, product.factory_entries, &imports, prefix)?;
        let archive = product.entry.archive.finish(outputs.exports, true)?;
        let mut object = object::Object {
            name: program.name().into(), kind: object::Kind::Library { prefix: prefix.to_owned(), header, binding },
            sections: emitted.sections, stack: emitted.stack, symbols: Vec::new(), imports, archive: Some(archive),
        };
        if let Some(factory) = outputs.resources {
            factory.emit(&mut object, emitted.factory_entries);
        }
        object.symbols.extend(emitted.positions.into_iter().map(|(name, (section, value))| object::Symbol {
            definition: object::Definition { name, section, value, function: true }, contract: Vec::new(),
        }));
        Ok(object)
    }

    /// SDK 现有构建 API 组合正式编译与链接；C/C++ 和 Rust 的 DLL ABI 保持。
    pub fn build(program: &ExecutableProgram, output: &Path) -> Result<()> {
        let prefix = output
            .file_stem()
            .and_then(|s| s.to_str())
            .ok_or("缺少 DLL 名称")?;
        crate::linker::link_object(compile_object(program, prefix)?, output)
    }
}
