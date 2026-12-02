//! 资源工厂把原执行映像和 B 生成的包装写入编译对象。
use super::{ElementCompletion, Resources};
use crate::ir::dataflow::{self, Span};
use crate::object::{self, CodeLayout, Definition, NativeFunctionPlan, Object, Relocation, ResourceBinding, Section, Symbol, Target, stack::Frame};
use std::{ffi::c_void, mem, ptr, slice, str};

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
    fn write_range_name(prefix: NameBytes, index: usize, output: *mut u8) -> usize;
    #[link_name = "bootstrap.resource_factory::generate_wrappers"]
    fn generate_wrappers(input: WrapperInput, output: *mut c_void, host: WrapperHost) -> WrapperStatus;
}

pub(crate) fn range_name(prefix: &str, index: usize) -> String {
    let input = NameBytes { bytes: prefix.as_ptr(), len: prefix.len() };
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

#[derive(Clone, Copy, Default)]
#[repr(C)]
struct NameBytes {
    bytes: *const u8,
    len: usize,
}

impl NameBytes {
    unsafe fn slice<'a>(self) -> &'a [u8] {
        unsafe { slice::from_raw_parts(self.bytes, self.len) }
    }

    unsafe fn text<'a>(self) -> &'a str {
        unsafe { str::from_utf8_unchecked(self.slice()) }
    }
}

#[repr(C)]
struct FactoryName {
    bytes: NameBytes,
    prefixed: u32,
    indexed: u32,
    index: usize,
}

impl FactoryName {
    unsafe fn render(&self, prefix: &str) -> String {
        let suffix = unsafe { self.bytes.text() };
        let prefix = if self.prefixed == 0 { "" } else { prefix };
        if self.indexed == 0 {
            format!("{prefix}{suffix}")
        } else {
            format!("{prefix}{suffix}{}", self.index)
        }
    }
}

#[repr(C)]
struct WrapperOutput {
    name: FactoryName,
    code_bytes: u64,
    data_bytes: u64,
    has_data: u32,
    unwind: NameBytes,
    record: *const [u8; 12],
    sections: NativeFunctionPlan,
}

#[repr(C)]
struct WrapperInput { types: u32, root: u32, tasks: u32, programs: usize, completions: usize }

#[repr(u32)]
#[allow(dead_code)]
enum WrapperStatus { Complete, NumberRange, ProgramStack, CompletionStack }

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
struct CompletionStorage {
    code: *mut u8,
    intervals: *mut u8,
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

#[repr(C)]
struct WrapperHost {
    ir: dataflow::Host,
    completion: CompletionHost,
    program: unsafe extern "C" fn(*const c_void, usize) -> ProgramCallInput,
    fields: unsafe extern "C" fn(*mut c_void, usize, usize, u16, NameBytes) -> Span,
    reserve: unsafe extern "C" fn(*mut c_void, u64) -> *mut u8,
    patch: unsafe extern "C" fn(*mut c_void, u64, u16, FactoryName),
    publish: unsafe extern "C" fn(*mut c_void, WrapperOutput),
    export_name: unsafe extern "C" fn(*mut c_void, NameBytes),
    export_definition: unsafe extern "C" fn(*mut c_void, usize),
}

#[derive(Default)]
struct CompletionBinding {
    data_section: usize,
    kind: u16,
    target: NameBytes,
}

struct WrapperStorage<'a> {
    resources: &'a Resources,
    prefix: &'a str,
    sections: Vec<Section>,
    symbols: Vec<Definition>,
    exports: Vec<String>,
    code: Vec<u8>,
    data: Vec<u8>,
    relocations: Vec<Relocation>,
    completion: CompletionBinding,
}

unsafe extern "C" fn program_input(context: *const c_void, index: usize) -> ProgramCallInput {
    let output = unsafe { &*context.cast::<WrapperStorage<'_>>() };
    let program = &output.resources.programs[index].1;
    ProgramCallInput {
        index,
        datasets: program.buffers.len(),
        textures: program.textures.len(),
        uniforms: Span::slice(&program.uniforms),
    }
}

unsafe extern "C" fn completion_input(
    context: *mut c_void, index: usize, data_section: usize, kind: u16, target: NameBytes,
) -> Span {
    let output = unsafe { &mut *context.cast::<WrapperStorage<'_>>() };
    output.completion = CompletionBinding { data_section, kind, target };
    Span::slice(&output.resources.completions[index])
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

unsafe extern "C" fn reserve_program_code(context: *mut c_void, capacity: u64) -> *mut u8 {
    let output = unsafe { &mut *context.cast::<WrapperStorage<'_>>() };
    output.code.reserve_exact(capacity as usize);
    output.code.as_mut_ptr()
}

unsafe extern "C" fn completion_storage(context: *mut c_void, capacity: u64, intervals: u64, fields: u32) -> CompletionStorage {
    let output = unsafe { &mut *context.cast::<WrapperStorage<'_>>() };
    output.code.reserve_exact(capacity as usize);
    output.data.reserve_exact(intervals as usize);
    output.relocations.reserve_exact(fields as usize * 2);
    CompletionStorage { code: output.code.as_mut_ptr(), intervals: output.data.as_mut_ptr() }
}

unsafe extern "C" fn completion_relocate(context: *mut c_void, interval_field: u64, call_field: u64, data_offset: u32) {
    let output = unsafe { &mut *context.cast::<WrapperStorage<'_>>() };
    let binding = &output.completion;
    output.relocations.extend([
        Relocation {
            offset: interval_field as usize, kind: binding.kind,
            target: Target::Section(binding.data_section, data_offset),
        },
        Relocation {
            offset: call_field as usize, kind: binding.kind,
            target: Target::Symbol(unsafe { binding.target.text() }.to_owned()),
        },
    ]);
}

unsafe extern "C" fn symbol_patch(context: *mut c_void, offset: u64, kind: u16, name: FactoryName) {
    let output = unsafe { &mut *context.cast::<WrapperStorage<'_>>() };
    let name = unsafe { name.render(output.prefix) };
    output.relocations.push(Relocation { offset: offset as usize, kind, target: Target::Symbol(name) });
}

unsafe extern "C" fn publish_wrapper(context: *mut c_void, wrapper: WrapperOutput) {
    let output = unsafe { &mut *context.cast::<WrapperStorage<'_>>() };
    unsafe { output.code.set_len(wrapper.code_bytes as usize) };
    if wrapper.has_data != 0 {
        unsafe { output.data.set_len(wrapper.data_bytes as usize) };
        output.sections.push(read_only(mem::take(&mut output.data), Vec::new()));
    }
    let (record, unwind) = if wrapper.unwind.len == 0 {
        ([0; 12], None)
    } else {
        unsafe { (*wrapper.record, Some(wrapper.unwind.slice().to_vec())) }
    };
    let section = object::append_sections(&mut output.sections, mem::take(&mut output.code),
        unwind, record, wrapper.sections, None);
    output.sections[section].relocations = mem::take(&mut output.relocations);
    let name = unsafe { wrapper.name.render(output.prefix) };
    output.symbols.push(Definition { name, section, value: 0, function: true });
}

unsafe extern "C" fn export_name(context: *mut c_void, name: NameBytes) {
    let output = unsafe { &mut *context.cast::<WrapperStorage<'_>>() };
    output.exports.push(unsafe { name.text() }.to_owned());
}

unsafe extern "C" fn export_definition(context: *mut c_void, index: usize) {
    let output = unsafe { &mut *context.cast::<WrapperStorage<'_>>() };
    output.exports.push(output.symbols[index].name.clone());
}

pub(super) fn wrappers(
    prefix: &str, resources: &Resources, types: u32, root: bool, tasks: bool,
) -> object::Result<(object::ObjectBytes, Vec<String>)> {
    let input = WrapperInput {
        types, root: u32::from(root), tasks: u32::from(tasks),
        programs: resources.programs.len(), completions: resources.completions.len(),
    };
    let mut output = WrapperStorage {
        prefix, resources, sections: Vec::new(), symbols: Vec::new(), exports: Vec::new(), code: Vec::new(),
        data: Vec::new(), relocations: Vec::new(), completion: CompletionBinding::default(),
    };
    let context = ptr::from_mut(&mut output).cast();
    let status = unsafe { generate_wrappers(input, context, WrapperHost {
        ir: dataflow::HOST,
        completion: CompletionHost {
            output: context, field: completion_field, limit: completion_limit,
            interval: completion_interval, reserve: completion_storage, relocate: completion_relocate,
        },
        program: program_input, fields: completion_input, reserve: reserve_program_code,
        patch: symbol_patch, publish: publish_wrapper, export_name, export_definition,
    }) };
    match status {
        WrapperStatus::Complete => {
            let entry = object::encode_entry_archive(prefix, &output.sections, &output.symbols)?;
            Ok((entry, output.exports))
        },
        WrapperStatus::NumberRange => Err("out of range integral type conversion attempted".into()),
        WrapperStatus::ProgramStack => Err("应用程序包装超出 Windows x64 栈位移或代码范围".into()),
        WrapperStatus::CompletionStack => Err("应用完成包装超出 Windows x64 栈位移或代码范围".into()),
    }
}
