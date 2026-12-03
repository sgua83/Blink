//! 资源工厂把原执行映像和 B 生成的包装写入编译对象。
use super::{ElementCompletion, Resources};
use crate::ir::{dataflow::{self, Span}, layout::Text};
use crate::object::{self, CodeLayout, Definition, Object, Relocation, ResourceBinding, Section, Symbol, Target, stack::Frame};
use std::{ffi::c_void, ptr, str};

pub(crate) struct ResourceFactory {
    prefix: String,
    factory: String,
    types: u32,
    programs: u32,
    image: Vec<u8>,
    ranges_symbol: Option<String>,
}

#[repr(C)]
struct ModuleFactoryPlan {
    image: usize,
    ranges: usize,
    text: usize,
    range_bytes: u64,
    code_bytes: u64,
    image_field: u64,
    ranges_field: u64,
    text_flags: u32,
    relocation: u16,
}

unsafe extern "C" {
    #[link_name = "bootstrap.resource_factory::plan_module_factory"]
    fn plan_module_factory(section: usize, bytes: u64, entries: u64, code: *mut u8) -> ModuleFactoryPlan;
    #[link_name = "bootstrap.resource_factory::write_factory_suffix"]
    fn write_factory_suffix(output: *mut u8) -> usize;
    #[link_name = "bootstrap.resource_factory::write_range_name"]
    fn write_range_name(prefix: Text, index: usize, output: *mut u8) -> usize;
    #[link_name = "bootstrap.resource_factory::encode_wrappers"]
    fn encode_wrappers(input: WrapperInput, resources: *const c_void, host: WrapperHost) -> WrapperResult;
}

pub(crate) fn range_name(prefix: &str, index: usize) -> String {
    let input = prefix.into();
    let mut output = Vec::with_capacity(prefix.len() + 35);
    unsafe {
        let length = write_range_name(input, index, output.as_mut_ptr());
        output.set_len(length);
        String::from_utf8_unchecked(output)
    }
}

impl ResourceFactory {
    pub(crate) fn new(
        prefix: String, types: u32, programs: u32, image: Vec<u8>, ranges_symbol: Option<String>,
    ) -> Self {
        let mut factory = prefix.clone();
        let mut suffix = [0; 10];
        let len = unsafe { write_factory_suffix(suffix.as_mut_ptr()) };
        factory.push_str(unsafe { str::from_utf8_unchecked(&suffix[..len]) });
        Self { prefix, factory, types, programs, image, ranges_symbol }
    }

    pub(crate) fn symbol(&self) -> &str {
        &self.factory
    }

    pub(crate) fn emit(self, object: &mut Object, entries: Vec<Relocation>) {
        let Self { prefix, factory, types, programs, image, ranges_symbol } = self;
        let mut code = Vec::with_capacity(64);
        let layout = unsafe {
            let layout = plan_module_factory(object.sections.len(), image.len() as u64, entries.len() as u64,
                code.as_mut_ptr());
            code.set_len(layout.code_bytes as usize);
            layout
        };
        object.sections.push(read_only(image, Vec::new()).initialized());
        if layout.range_bytes != 0 {
            object.sections.push(read_only(vec![0; layout.range_bytes as usize], entries).initialized());
        }
        let relocations = [(layout.image_field, layout.image), (layout.ranges_field, layout.ranges)]
            .into_iter().map(|(offset, section)| Relocation {
                offset: offset as usize, kind: layout.relocation, target: Target::Section(section, 0),
            }).collect();
        object.sections.push(Section {
            name: ".text".into(), bytes: code, flags: layout.text_flags, relocations,
            associated: Vec::new(), layout: Some(CodeLayout::ResourceFactory),
        }.initialized());
        object.symbols.push(Symbol {
            definition: Definition { name: factory.clone(), section: layout.text, value: 0, function: true },
            contract: Vec::new(),
        });
        if let Some(name) = ranges_symbol {
            object.symbols.push(Symbol {
                definition: Definition { name, section: layout.ranges, value: 0, function: false },
                contract: Vec::new(),
            });
        }
        object.stack.push(Frame { name: factory.clone(), coff: Some((layout.text, 0)), local: 0, calls: Vec::new() });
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
struct WrapperInput {
    prefix: Text,
    types: u32,
    root: u32,
    tasks: u32,
    programs: usize,
    completions: usize,
}

#[repr(u32)]
#[allow(dead_code)] // Returned by Blink's wrapper encoder.
enum WrapperStatus { Complete, NumberRange, ProgramStack, CompletionStack }

#[repr(C)]
struct WrapperResult {
    archive: object::EntryArchive,
    status: WrapperStatus,
    coff: object::CoffError,
}

#[repr(C)]
struct ProgramCallInput {
    index: usize,
    datasets: usize,
    textures: usize,
    uniforms: Span,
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
struct WrapperHost {
    ir: dataflow::Host,
    program: unsafe extern "C" fn(*const c_void, usize) -> ProgramCallInput,
    fields: unsafe extern "C" fn(*const c_void, usize) -> Span,
    field: unsafe extern "C" fn(*const c_void, u32) -> CompletionField,
    limit: unsafe extern "C" fn(*const c_void, usize) -> CompletionLimit,
    interval: unsafe extern "C" fn(*const c_void, usize) -> CompletionInterval,
    exports: *mut c_void,
    export_name: unsafe extern "C" fn(*mut c_void, Text),
}

unsafe extern "C" fn program_input(context: *const c_void, index: usize) -> ProgramCallInput {
    let resources = unsafe { &*context.cast::<Resources>() };
    let program = &resources.programs[index].1;
    ProgramCallInput {
        index,
        datasets: program.buffers.len(),
        textures: program.textures.len(),
        uniforms: Span::slice(&program.uniforms),
    }
}

unsafe extern "C" fn completion_input(context: *const c_void, index: usize) -> Span {
    let resources = unsafe { &*context.cast::<Resources>() };
    Span::slice(&resources.completions[index])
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

unsafe extern "C" fn export_name(context: *mut c_void, name: Text) {
    let exports = unsafe { &mut *context.cast::<Vec<String>>() };
    exports.push(unsafe { name.as_str() }.to_owned());
}

pub(super) fn wrappers(
    prefix: &str, resources: &Resources, types: u32, root: bool, tasks: bool,
) -> object::Result<(object::ObjectBytes, Vec<String>)> {
    let input = WrapperInput {
        prefix: prefix.into(),
        types,
        root: u32::from(root),
        tasks: u32::from(tasks),
        programs: resources.programs.len(),
        completions: resources.completions.len(),
    };
    let mut exports = Vec::new();
    let result = unsafe { encode_wrappers(input, ptr::from_ref(resources).cast(), WrapperHost {
        ir: dataflow::HOST,
        program: program_input,
        fields: completion_input,
        field: completion_field,
        limit: completion_limit,
        interval: completion_interval,
        exports: ptr::from_mut(&mut exports).cast(),
        export_name,
    }) };
    match result.status {
        WrapperStatus::Complete => {}
        WrapperStatus::NumberRange => return Err("out of range integral type conversion attempted".into()),
        WrapperStatus::ProgramStack => return Err("应用程序包装超出 Windows x64 栈位移或代码范围".into()),
        WrapperStatus::CompletionStack => return Err("应用完成包装超出 Windows x64 栈位移或代码范围".into()),
    }
    result.coff.check()?;
    Ok((result.archive.into_bytes()?, exports))
}

