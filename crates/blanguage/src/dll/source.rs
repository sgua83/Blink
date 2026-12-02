//! 算法 DLL 的原生输入与 B 输出的对象存储。
use crate::{
    ExecutableProgram, ast::Target,
    application::factory::{ResourceFactory, read_only},
    ir::layout::Text,
    object::{self, Definition, NativeFunctionPlan, Relocation, Section, Target as Address},
    resource::ModuleImage,
};
use std::{ffi::c_void, mem, mem::{offset_of, size_of}, ptr};

#[repr(C)]
struct ImageAbi {
    bytes: usize,
    codes: usize,
    word: usize,
}

#[repr(C)]
struct ImagePlan {
    data: usize,
    descriptor: usize,
    table: usize,
    table_bytes: usize,
    stride: usize,
    relocation: u16,
}

#[repr(C)]
struct EntryInput {
    first: usize,
    cpu: usize,
    gpu: usize,
    factories: u32,
    data: *const u8,
    datasets: usize,
    uniforms: u32,
}

#[repr(C)]
struct EntryPatch {
    offset: usize,
    section: usize,
    kind: u16,
    symbol: Text,
}

#[repr(C)]
struct EntryOutput {
    suffix: Text,
    code: usize,
    unwind: Text,
    record: *const [u8; 12],
    sections: NativeFunctionPlan,
}

#[repr(C)]
struct EntryHost {
    reserve: unsafe extern "C" fn(*mut c_void, usize) -> *mut u8,
    patch: unsafe extern "C" fn(*mut c_void, EntryPatch),
    publish: unsafe extern "C" fn(*mut c_void, EntryOutput),
}

#[repr(u32)]
#[allow(dead_code)]
enum EntryStatus { Complete, NumberRange, StackRange }

unsafe extern "C" {
    #[link_name = "bootstrap.dll_output::write_image"]
    fn write_image(section: usize, bytes: usize, codes: usize, kind: u32, abi: ImageAbi, output: *mut u8) -> ImagePlan;
    #[link_name = "bootstrap.dll_output::write_entries"]
    fn write_entries(input: EntryInput, output: *mut c_void, host: EntryHost) -> EntryStatus;
}

fn image(
    sections: &mut Vec<Section>, bytes: Vec<u8>, cpu: Option<(&[(String, crate::native::NativeCode)], Option<String>)>,
) -> usize {
    let mut descriptor = vec![0; size_of::<ModuleImage>()];
    let (kind, codes) = match &cpu {
        None => (0, 0),
        Some((functions, None)) => (1, functions.len()),
        Some((functions, Some(_))) => (2, functions.len()),
    };
    let plan = unsafe { write_image(sections.len(), bytes.len(), codes, kind, ImageAbi {
        bytes: offset_of!(ModuleImage, bytes), codes: offset_of!(ModuleImage, codes), word: size_of::<usize>(),
    }, descriptor.as_mut_ptr()) };
    if plan.table_bytes != 0 {
        let (functions, _) = cpu.as_ref().unwrap();
        let relocations = functions.iter().enumerate().map(|(index, (name, _))| Relocation {
            offset: index * plan.stride, kind: plan.relocation, target: Address::Symbol(name.clone()),
        }).collect();
        sections.push(read_only(vec![0; plan.table_bytes], relocations));
    }
    sections.push(read_only(bytes, Vec::new()));
    let mut relocations = vec![Relocation {
        offset: offset_of!(ModuleImage, data), kind: plan.relocation, target: Address::Section(plan.data, 0),
    }];
    if let Some((_, symbol)) = cpu {
        relocations.push(Relocation {
            offset: offset_of!(ModuleImage, code), kind: plan.relocation,
            target: symbol.map_or(Address::Section(plan.table, 0), Address::Symbol),
        });
    }
    sections.push(read_only(descriptor, relocations));
    plan.descriptor
}

struct Storage<'a> {
    prefix: &'a str,
    sections: Vec<Section>,
    symbols: Vec<Definition>,
    code: Vec<u8>,
    relocations: Vec<Relocation>,
}

unsafe extern "C" fn reserve(context: *mut c_void, capacity: usize) -> *mut u8 {
    let output = unsafe { &mut *context.cast::<Storage<'_>>() };
    output.code.reserve_exact(capacity);
    output.code.as_mut_ptr()
}

unsafe extern "C" fn patch(context: *mut c_void, field: EntryPatch) {
    let output = unsafe { &mut *context.cast::<Storage<'_>>() };
    let target = if field.symbol.bytes.is_null() {
        Address::Section(field.section, 0)
    } else {
        Address::Symbol(unsafe { field.symbol.as_str() }.to_owned())
    };
    output.relocations.push(Relocation { offset: field.offset, kind: field.kind, target });
}

unsafe extern "C" fn publish(context: *mut c_void, entry: EntryOutput) {
    let output = unsafe { &mut *context.cast::<Storage<'_>>() };
    unsafe { output.code.set_len(entry.code) };
    let (record, unwind) = if entry.record.is_null() {
        ([0; 12], None)
    } else {
        unsafe { (*entry.record, Some(entry.unwind.as_bytes().to_vec())) }
    };
    let section = object::append_sections(&mut output.sections, mem::take(&mut output.code),
        unwind, record, entry.sections, None);
    output.sections[section].relocations = mem::take(&mut output.relocations);
    let suffix = unsafe { entry.suffix.as_str() };
    let name = format!("{}{suffix}", output.prefix);
    output.symbols.push(Definition { name, section, value: 0, function: true });
}

pub(super) struct Compiled {
    pub(super) entry: object::ObjectBytes,
    pub(super) functions: Vec<(String, crate::native::NativeCode)>,
    pub(super) resources: Option<ResourceFactory>,
    pub(super) exports: Vec<String>,
}

pub(super) fn compile(
    p: &ExecutableProgram, prefix: &str, dataset_addresses: &[u8], uniforms: u32, worker: &crate::compiler::Worker,
) -> object::Result<Compiled> {
    let mut sections = Vec::new();
    let mut functions = Vec::new();
    let mut resources = None;
    let cpu = if p.target() == Target::Gpu {
        None
    } else {
        let mut entry = |name: Option<&str>, code| {
            let index = functions.len();
            let name = name.map(str::to_owned).unwrap_or_else(|| format!("__blink_range_{prefix}_{index}"));
            functions.push((name, code));
            index
        };
        let root = crate::native::program::compile_linked(worker, p, &mut entry).map_err(std::io::Error::other)?;
        let ranges = if let Some(directory) = &p.resources {
            let image = crate::resource::compile_linked(directory, &[], worker, |code| entry(None, code))
                .map_err(|error| std::io::Error::other(error.to_string()))?;
            let resource_prefix = crate::application::resource_prefix(p.name());
            let ranges = format!("{resource_prefix}_ranges");
            resources = Some(ResourceFactory::new(
                resource_prefix, directory.types.len().try_into()?, directory.programs.len().try_into()?,
                image, Some(ranges.clone()),
            ));
            Some(ranges)
        } else {
            None
        };
        Some(image(&mut sections, crate::resource::compiler_output(&root), Some((&functions, ranges))))
    };
    let gpu = if p.target() == Target::Cpu {
        None
    } else {
        let root = crate::spirv::program::compile_in(worker, p).map_err(std::io::Error::other)?;
        Some(image(&mut sections, root.compiler_output_bytes(), None))
    };

    let input = EntryInput {
        first: sections.len(), cpu: cpu.unwrap_or(usize::MAX), gpu: gpu.unwrap_or(usize::MAX),
        factories: u32::from(resources.is_some()), data: dataset_addresses.as_ptr(),
        datasets: dataset_addresses.len(), uniforms,
    };
    let mut storage = Storage { prefix, sections, symbols: Vec::new(), code: Vec::new(), relocations: Vec::new() };
    let status = unsafe { write_entries(input, ptr::from_mut(&mut storage).cast(), EntryHost { reserve, patch, publish }) };
    match status {
        EntryStatus::Complete => {}
        EntryStatus::NumberRange => return Err("out of range integral type conversion attempted".into()),
        EntryStatus::StackRange => return Err("算法 DLL 宿主入口超出 Windows x64 栈位移或代码范围".into()),
    }
    let entry = object::encode_entry_archive(prefix, &storage.sections, &storage.symbols)?;
    let exports = storage.symbols.into_iter().map(|symbol| symbol.name).collect();
    Ok(Compiled { entry, functions, resources, exports })
}
