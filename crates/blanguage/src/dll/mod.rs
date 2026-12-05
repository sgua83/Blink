//! Windows x64 DLL 输出；同一接口同时生成 C/C++ 头文件与 Rust 安全包装器。
use crate::{
    ExecutableProgram,
    application::factory::{ResourceFactory, range_name},
    ast::Target,
    ir::{dll_identifier as identifier, layout::{DllLayoutHost, LayoutInterface, Text, invalid_dll_identifier},
        properties::{Host as TypeHost, DATASET_PATH_TYPES}},
};
use std::{ffi::c_void, path::Path, ptr};
type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;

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

unsafe extern "C" {
    #[link_name = "bootstrap.dll_output::write_interface"]
    fn write_interface(input: InterfaceInput, host: InterfaceHost) -> InterfaceResult;
}

fn interface(p: &ExecutableProgram, prefix: &str) -> Result<(String, String, Vec<u8>, u32)> {
    let input = InterfaceInput {
        prefix: prefix.into(),
        c_template: include_str!("header.h.in").into(),
        rust_template: include_str!("binding.rs.in").into(),
        datasets: p.buffers().len(),
        uniforms: p.uniforms().len(),
        extra_resources: u32::from(!p.accelerations().is_empty() || !p.textures().is_empty()),
    };
    let mut header = String::new();
    let mut binding = String::new();
    let mut dataset_addresses = vec![0; input.datasets];
    let program: &crate::ir::Program = p;
    let result = unsafe { write_interface(input, InterfaceHost {
        layout: DllLayoutHost::new(&mut header, &mut binding),
        program: ptr::from_ref(&program).cast(),
        values: LayoutInterface::for_program::<crate::ir::Program>(),
        types: DATASET_PATH_TYPES,
        dataset_flags: dataset_addresses.as_mut_ptr(),
    }) };
    match result.status {
        InterfaceStatus::Complete => Ok((header, binding, dataset_addresses, result.uniforms.try_into()?)),
        InterfaceStatus::Resource => Err("DLL 数据接口目前支持纯值 dataset 与 uniform；view、纹理和加速结构需要原生 Rust 资源 API".into()),
        InterfaceStatus::Identifier => Err(invalid_dll_identifier(unsafe { result.invalid.as_str() })),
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
pub(crate) fn compile_in(
    worker: &crate::compiler::Worker,
    program: &ExecutableProgram,
    prefix: &str,
) -> Result<crate::object::Object> {
    let prefix = identifier(prefix)?;
    let (header, binding, dataset_addresses, uniforms) = interface(program, prefix)?;
    let mut functions = Vec::new();
    let mut resources = None;
    let cpu = if program.target() == Target::Gpu {
        None
    } else {
        let mut entry = |name: Option<&str>, code| {
            let index = functions.len();
            let name = name.map(str::to_owned).unwrap_or_else(|| range_name(prefix, index));
            functions.push((name, code));
            index
        };
        let root = crate::native::program::compile_linked(worker, program, &mut entry)
            .map_err(std::io::Error::other)?;
        if let Some(directory) = &program.resources {
            let image = crate::resource::compile_linked(directory, &[], worker, |code| entry(None, code))
                .map_err(|error| std::io::Error::other(error.to_string()))?;
            let resource_prefix = crate::application::resource_prefix(program.name());
            resources = Some(ResourceFactory::new(
                resource_prefix, directory.types.len().try_into()?, directory.programs.len().try_into()?,
                image, true,
            ));
        }
        Some(crate::resource::compiler_output(&root))
    };
    let gpu = if program.target() == Target::Cpu {
        None
    } else {
        let root = crate::spirv::program::compile_in(worker, program).map_err(std::io::Error::other)?;
        Some(root.compiler_output_bytes())
    };
    let range_table = resources.as_ref().and_then(ResourceFactory::range_table);
    let (entry, mut exports) = crate::object::encode_dll_entry(
        prefix, cpu.as_deref(), gpu.as_deref(), range_table, &functions, &dataset_addresses, uniforms,
    )?;
    let imports = program.imports.clone();
    let factory_entry_count = resources.as_ref().map_or(0, |_| functions.len());
    let emitted = crate::object::module_code(functions, factory_entry_count, &imports, prefix)?;
    if let Some(resource) = &resources {
        exports.push(resource.symbol().to_owned());
    }
    let archive = crate::object::compile_archive(entry, exports, true);
    let mut object = crate::object::Object {
        name: program.name().into(),
        kind: crate::object::Kind::Library {
            prefix: prefix.to_owned(),
            header,
            binding,
        },
        sections: emitted.sections,
        stack: emitted.stack,
        symbols: Vec::new(),
        imports,
        archive: Some(archive),
    };
    if let Some(factory) = resources {
        factory.emit(&mut object, emitted.factory_entries);
    }
    object.symbols.extend(emitted.positions.into_iter().map(|(name, (section, value))| crate::object::Symbol {
        definition: crate::object::Definition { name, section, value, function: true },
        contract: Vec::new(),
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
