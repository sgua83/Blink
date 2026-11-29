//! 资源工厂在原编译COFF持有已编码映像和代码地址表。
use super::ElementCompletion;
use crate::ir::dataflow::Span;
use std::ffi::c_void;
use crate::object::{CodeLayout, Definition, Object, Relocation, ResourceBinding, Section, Symbol, Target, stack::Frame};
pub(crate) struct ResourceFactory {
    prefix: String,
    factory: String,
    types: u32,
    programs: u32,
    image: Vec<u8>,
    ranges_symbol: Option<String>,
}

#[repr(C)]
struct ModuleFactoryCode {
    length: u64,
    image_field: u64,
    ranges_field: u64,
}

unsafe extern "C" {
    #[link_name = "bootstrap.x64_instruction::module_factory_code"]
    fn module_factory_code(bytes: u64, codes: u64, output: *mut u8) -> ModuleFactoryCode;
}

impl ResourceFactory {
    pub(crate) fn new(
        prefix: String, types: u32, programs: u32, image: Vec<u8>, ranges_symbol: Option<String>,
    ) -> Self {
        let factory = format!("{prefix}_resources");
        Self { prefix, factory, types, programs, image, ranges_symbol }
    }

    pub(crate) fn symbol(&self) -> &str {
        &self.factory
    }

    pub(crate) fn emit(self, object: &mut Object, entries: Vec<Relocation>) {
        let Self { prefix, factory, types, programs, image, ranges_symbol } = self;
        let bytes = image.len() as u64;
        let codes = entries.len() as u64;
        let image_section = object.sections.len();
        object.sections.push(read_only(image, Vec::new()).initialized());
        let ranges_section = if entries.is_empty() {
            // An empty slice still carries a valid aligned address.
            image_section
        } else {
            let section = object.sections.len();
            object.sections.push(read_only(vec![0; entries.len() * 8], entries).initialized());
            section
        };
        let mut entry = vec![0; 64];
        let layout = unsafe { module_factory_code(bytes, codes, entry.as_mut_ptr()) };
        entry.truncate(layout.length as usize);
        let section = object.sections.len();
        object.sections.push(Section {
            name: ".text".into(), bytes: entry, flags: 0x60501020,
            relocations: vec![
                Relocation { offset: layout.image_field as usize, kind: 1, target: Target::Section(image_section, 0) },
                Relocation { offset: layout.ranges_field as usize, kind: 1, target: Target::Section(ranges_section, 0) },
            ],
            associated: Vec::new(), layout: Some(CodeLayout::ResourceFactory),
        }.initialized());
        object.symbols.push(Symbol {
            definition: Definition { name: factory.clone(), section, value: 0, function: true },
            contract: Vec::new(),
        });
        if let Some(name) = ranges_symbol {
            object.symbols.push(Symbol {
                definition: Definition { name, section: ranges_section, value: 0, function: false },
                contract: Vec::new(),
            });
        }
        object.stack.push(Frame { name: factory.clone(), coff: Some((section, 0)), local: 0, calls: Vec::new() });
        object.archive.as_mut().unwrap().resources = Some(ResourceBinding {
            prefix, types, programs, abi: crate::resource::ABI.to_vec(), code: vec![factory],
        });
    }
}

pub(crate) fn read_only(bytes: Vec<u8>, relocations: Vec<Relocation>) -> Section {
    Section {
        name: ".rdata".into(), bytes, flags: 0x40401040, relocations,
        associated: Vec::new(), layout: None,
    }
}

#[repr(C)]
struct FrameCreateCode {
    length: u64,
    factory_field: u64,
    count_field: u64,
    target_field: u64,
}

#[repr(C)]
struct ResourceTailCode {
    length: u64,
    base_field: u64,
    target_field: u64,
}

#[repr(C)]
struct ProgramUniformArgument {
    tag: u32,
    scalar: crate::builtin_types::ScalarEncoding,
}

#[repr(C)]
struct ProgramCallLayout {
    frame: u32,
    datasets: u32,
    values: u32,
    textures: u32,
    capacity: u64,
}

#[repr(C)]
struct ProgramCallCode {
    length: u64,
    function_end: u32,
    prolog: u32,
    base_field: u64,
    call_field: u64,
}

#[repr(C)]
struct CompletionLimit {
    parameter: usize,
    distance: u32,
}

#[repr(C)]
struct CompletionInterval {
    lower: u64,
    upper: u64,
}

#[repr(C)]
struct CompletionField {
    offset: u32,
    known_mask: u64,
    known_value: u64,
    intervals: Span,
    limits: Span,
}

#[repr(C)]
struct CompletionCode {
    length: u64,
    function_end: u32,
    prolog: u32,
}

#[repr(C)]
struct CompletionStorage {
    code: *mut u8,
    intervals: *mut u8,
}

#[repr(u32)]
#[allow(dead_code)]
enum CompletionStatus {
    Complete,
    NumberRange,
    StackRange,
}

#[repr(C)]
struct CompletionImage {
    code: CompletionCode,
    interval_bytes: u64,
    frame: u32,
    status: CompletionStatus,
}

#[repr(C)]
struct CompletionHost {
    output: *mut c_void,
    field: unsafe extern "C" fn(*const c_void, u32) -> CompletionField,
    limit: unsafe extern "C" fn(*const c_void, usize) -> CompletionLimit,
    interval: unsafe extern "C" fn(*const c_void, usize) -> CompletionInterval,
    reserve: unsafe extern "C" fn(*mut c_void, u64, u64, u32) -> CompletionStorage,
    relocate: unsafe extern "C" fn(*mut c_void, u64, u64, u32),
}

struct CompletionOutput {
    data_section: usize,
    data: Vec<u8>,
    code: Vec<u8>,
    relocations: Vec<Relocation>,
}

unsafe extern "C" fn completion_field(fields: *const c_void, index: u32) -> CompletionField {
    let field = unsafe { &*fields.cast::<ElementCompletion>().add(index as usize) };
    CompletionField {
        offset: field.offset,
        known_mask: field.known_bits.0,
        known_value: field.known_bits.1,
        intervals: Span::slice(&field.intervals),
        limits: Span::slice(&field.limits),
    }
}

unsafe extern "C" fn completion_limit(limits: *const c_void, index: usize) -> CompletionLimit {
    let (parameter, distance) = unsafe { *limits.cast::<(usize, u32)>().add(index) };
    CompletionLimit { parameter, distance }
}

unsafe extern "C" fn completion_interval(intervals: *const c_void, index: usize) -> CompletionInterval {
    let (lower, upper) = unsafe { *intervals.cast::<(u64, u64)>().add(index) };
    CompletionInterval { lower, upper }
}

unsafe extern "C" fn completion_storage(
    output: *mut c_void, capacity: u64, intervals: u64, fields: u32,
) -> CompletionStorage {
    let output = unsafe { &mut *output.cast::<CompletionOutput>() };
    output.code.reserve_exact(capacity as usize);
    output.data.reserve_exact(intervals as usize);
    output.relocations.reserve_exact(fields as usize * 2);
    CompletionStorage { code: output.code.as_mut_ptr(), intervals: output.data.as_mut_ptr() }
}

unsafe extern "C" fn completion_relocate(
    output: *mut c_void, interval_field: u64, call_field: u64, data_offset: u32,
) {
    let output = unsafe { &mut *output.cast::<CompletionOutput>() };
    output.relocations.push(Relocation {
        offset: interval_field as usize,
        kind: 4,
        target: Target::Section(output.data_section, data_offset),
    });
    output.relocations.push(external(call_field, "blink_complete_field"));
}

unsafe extern "C" {
    #[link_name = "bootstrap.x64_instruction::frame_create_code"]
    fn frame_create_code(output: *mut u8) -> FrameCreateCode;
    #[link_name = "bootstrap.x64_instruction::resource_allocate_code"]
    fn resource_allocate_code(index: u32, output: *mut u8) -> ResourceTailCode;
    #[link_name = "bootstrap.x64_instruction::task_start_code"]
    fn task_start_code(output: *mut u8) -> ResourceTailCode;
    #[link_name = "bootstrap.x64_instruction::program_call_layout"]
    fn program_call_layout(datasets: u32, values: u32, textures: u32) -> ProgramCallLayout;
    #[link_name = "bootstrap.x64_instruction::program_call_code"]
    fn program_call_code(
        layout: ProgramCallLayout,
        program: u32,
        datasets: u32,
        arguments: *const ProgramUniformArgument,
        values: u32,
        textures: u32,
        output: *mut u8,
    ) -> ProgramCallCode;
    #[link_name = "bootstrap.x64_instruction::emit_completion"]
    fn emit_completion(fields: *const c_void, count: u32, host: CompletionHost) -> CompletionImage;
}

pub(crate) fn external(offset: u64, name: &str) -> Relocation {
    Relocation { offset: offset as usize, kind: 4, target: Target::Symbol(name.into()) }
}

pub(crate) fn wrapper(
    sections: &mut Vec<Section>,
    symbols: &mut Vec<Definition>,
    name: String,
    code: Vec<u8>,
    relocations: Vec<Relocation>,
    unwind: Option<(u32, Vec<u8>)>,
) {
    let section = crate::object::function_sections(sections, code, unwind, None);
    symbols.push(Definition { name, section, value: 0, function: true });
    sections[section].relocations = relocations;
}

pub(crate) fn call_unwind(prolog: u32, frame: u32) -> Vec<u8> {
    let prolog = prolog as u8;
    crate::native::unwind_info(prolog, &[crate::native::UnwindOperation::allocate(prolog, frame)])
}

pub(super) fn wrappers(
    prefix: &str,
    resources: &super::Resources,
    types: u32,
    root: bool,
    tasks: bool,
) -> crate::object::Result<crate::object::ObjectBytes> {
    let mut sections = Vec::new();
    let mut symbols = Vec::new();
    let mut code = [0u8; 32];
    if root {
        let row = unsafe { frame_create_code(code.as_mut_ptr()) };
        wrapper(&mut sections, &mut symbols, "blink_create".into(), code[..row.length as usize].to_vec(), vec![
            external(row.factory_field, "__blink_module_factories"),
            external(row.count_field, "__blink_module_count"),
            external(row.target_field, "blink_create_frame"),
        ], None);
    }
    let base = format!("{prefix}_type_base");
    for index in 0..types {
        let row = unsafe { resource_allocate_code(index, code.as_mut_ptr()) };
        wrapper(&mut sections, &mut symbols, format!("{prefix}_allocate_{index}"), code[..row.length as usize].to_vec(), vec![
            external(row.base_field, &base), external(row.target_field, "blink_allocate"),
        ], None);
    }
    if tasks {
        let row = unsafe { task_start_code(code.as_mut_ptr()) };
        wrapper(&mut sections, &mut symbols, format!("{prefix}_task_start"), code[..row.length as usize].to_vec(), vec![
            external(row.base_field, &base), external(row.target_field, "blink_task_start"),
        ], None);
    }
    let base = format!("{prefix}_program_base");
    for (index, (_, program)) in resources.programs.iter().enumerate() {
        let arguments: Vec<_> = program.uniforms.iter().flat_map(|uniform| &uniform.ty.components)
            .map(|&(scalar, _)| ProgramUniformArgument {
                tag: crate::resource::scalar_tag(scalar),
                scalar: scalar.into(),
            }).collect();
        let datasets = u32::try_from(program.buffers.len())?;
        let values = u32::try_from(arguments.len())?;
        let textures = u32::try_from(program.textures.len())?;
        let layout = unsafe { program_call_layout(datasets, values, textures) };
        if layout.capacity == 0 {
            return Err("应用程序包装超出 Windows x64 栈位移或代码范围".into());
        }
        let frame = layout.frame;
        let mut code = Vec::with_capacity(layout.capacity as usize);
        let row = unsafe {
            let row = program_call_code(layout, u32::try_from(index)?, datasets, arguments.as_ptr(),
                values, textures, code.as_mut_ptr());
            code.set_len(row.length as usize);
            row
        };
        wrapper(&mut sections, &mut symbols, format!("{prefix}_run_{index}"), code, vec![
            external(row.base_field, &base), external(row.call_field, "blink_run"),
        ], Some((row.function_end, call_unwind(row.prolog, frame))));
    }
    for (index, fields) in resources.completions.iter().enumerate() {
        let mut output = CompletionOutput {
            data_section: sections.len(),
            data: Vec::new(),
            code: Vec::new(),
            relocations: Vec::new(),
        };
        let count = u32::try_from(fields.len())?;
        let image = unsafe {
            emit_completion(fields.as_ptr().cast(), count, CompletionHost {
                output: std::ptr::from_mut(&mut output).cast(),
                field: completion_field,
                limit: completion_limit,
                interval: completion_interval,
                reserve: completion_storage,
                relocate: completion_relocate,
            })
        };
        match image.status {
            CompletionStatus::Complete => {}
            CompletionStatus::NumberRange => return Err("out of range integral type conversion attempted".into()),
            CompletionStatus::StackRange => return Err("应用完成包装超出 Windows x64 栈位移或代码范围".into()),
        }
        // B initialized both original section buffers before returning the layout.
        unsafe {
            output.code.set_len(image.code.length as usize);
            output.data.set_len(image.interval_bytes as usize);
        }
        sections.push(read_only(output.data, Vec::new()));
        wrapper(&mut sections, &mut symbols, format!("{prefix}_complete_{index}"), output.code,
            output.relocations, Some((image.code.function_end, call_unwind(image.code.prolog, image.frame))));
    }
    crate::object::encode_entry_archive(prefix, &sections, &symbols)
}
