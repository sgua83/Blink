//! 应用编译产物：入口、标准输出、导入跳板和展开信息都在编译阶段生成。
use super::{Definition, Import, Relocation, Result, Section, SectionData, Symbol, Target, stack::{Frame, Call}};
use crate::native::{NativeCode, NativeSymbol, unwind_info, UnwindOperation};
use crate::builtin_types::ScalarEncoding;
use super::coff::facts::observations::Layout;
use std::{collections::BTreeMap, ffi::c_void, mem::MaybeUninit, ptr};
#[repr(C)]
struct SymbolEncoding {
    length: u64,
    field: u64,
}

#[repr(C)]
struct ApplicationEntry {
    length: u32,
    frame: u32,
    prolog: u32,
    main_field: u32,
    exit_field: u32,
}

#[repr(C)]
struct PrintEncoding {
    length: u32,
    unwind_length: u32,
    local: u32,
    create_locale: u32,
    format: u32,
    free_locale: u32,
    stdout_handle: u32,
    write: u32,
}

#[repr(C)]
struct RuntimeFunctionFields {
    begin: u32,
    end: u32,
    unwind: u32,
    relocation: u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.unwind::runtime_function"]
    fn runtime_function(end: u32, output: *mut u8) -> RuntimeFunctionFields;
    #[link_name = "bootstrap.x64_instruction::print_helper"]
    fn print_helper(scalar: ScalarEncoding, output: *mut u8, unwind: *mut u8) -> PrintEncoding;
    #[link_name = "bootstrap.x64_instruction::import_transfer"]
    fn import_transfer(tail: u32, output: *mut u8) -> SymbolEncoding;
    #[link_name = "bootstrap.x64_instruction::application_entry"]
    fn application_entry(output: *mut u8) -> ApplicationEntry;
}

fn put64(v: &mut [u8], at: usize, n: u64) {
    v[at..at + 8].copy_from_slice(&n.to_le_bytes());
}
fn kernel(name: &'static str) -> Import {
    Import {
        dll: "KERNEL32.dll".into(),
        name: name.into(),
    }
}
fn ucrt(name: &'static str) -> Import {
    Import {
        dll: "ucrtbase.dll".into(),
        name: name.into(),
    }
}
fn function(sections: &mut Vec<Section>, frames: &mut Vec<Frame>, name: String, local: u32, calls: Vec<Call>, bytes: Vec<u8>, unwind: Option<(u32, Vec<u8>)>, layout: Option<Layout>) -> usize {
    let text = function_sections(sections, bytes, unwind, layout);
    frames.push(Frame { name, coff: Some((text, 0)), local, calls });
    text
}

pub(crate) fn function_sections(
    sections: &mut Vec<Section>,
    bytes: Vec<u8>,
    unwind: Option<(u32, Vec<u8>)>,
    layout: Option<Layout>,
) -> usize {
    let text = sections.len();
    sections.push(Section {
        name: ".text".into(), bytes, flags: 0x60501020,
        relocations: Vec::new(), associated: Vec::new(), layout,
    });
    if let Some((end, unwind)) = unwind {
        let pdata = text + 1;
        let xdata = text + 2;
        sections[text].associated = vec![pdata, xdata];
        let mut bytes = Vec::with_capacity(12);
        let fields = unsafe {
            let fields = runtime_function(end, bytes.as_mut_ptr());
            bytes.set_len(12);
            fields
        };
        sections.push(Section {
            name: ".pdata".into(), bytes, flags: 0x40301040,
            relocations: [(fields.begin, text), (fields.end, text), (fields.unwind, xdata)].into_iter()
                .map(|(offset, section)| Relocation {
                    offset: offset as usize,
                    kind: fields.relocation as u16,
                    target: Target::Section(section, 0),
                }).collect(),
            associated: Vec::new(), layout: None,
        });
        sections.push(Section {
            name: ".xdata".into(), bytes: unwind, flags: 0x40301040,
            relocations: Vec::new(), associated: Vec::new(), layout: None,
        });
    }
    text
}
struct Helper {
    local: u32,
    end: u32,
    bytes: Vec<u8>,
    patches: Vec<(usize, Import)>,
    unwind: Vec<u8>,
}
fn print(scalar: crate::ir::Scalar) -> Helper {
    let mut bytes = Vec::with_capacity(224);
    let mut unwind = Vec::with_capacity(12);
    let encoded = unsafe {
        let encoded = print_helper(scalar.into(), bytes.as_mut_ptr(), unwind.as_mut_ptr());
        bytes.set_len(encoded.length as usize);
        unwind.set_len(encoded.unwind_length as usize);
        encoded
    };
    let mut patches = Vec::with_capacity(if encoded.create_locale == 0 { 2 } else { 5 });
    if encoded.create_locale != 0 {
        patches.extend([
            (encoded.create_locale as usize, ucrt("_create_locale")),
            (encoded.format as usize, ucrt("__stdio_common_vsprintf")),
            (encoded.free_locale as usize, ucrt("_free_locale")),
        ]);
    }
    patches.extend([
        (encoded.stdout_handle as usize, kernel("GetStdHandle")),
        (encoded.write as usize, kernel("WriteFile")),
    ]);
    Helper { local: encoded.local, end: encoded.length, bytes, patches, unwind }
}
pub(crate) struct EmittedFunctions {
    pub(crate) sections: Vec<Section<SectionData<Vec<u8>>>>,
    pub(crate) positions: BTreeMap<String, (usize, u32)>,
    pub(crate) stack: Vec<Frame>,
    pub(crate) factory_entries: Vec<Relocation>,
    pub(crate) stack_bytes: u32,
    first_factory_frame: usize,
}

impl EmittedFunctions {
    pub(crate) fn factory_symbols(&self) -> impl Iterator<Item = Symbol> + '_ {
        let start = self.first_factory_frame;
        self.stack[start..start + self.factory_entries.len()].iter().map(|frame| {
            let (section, value) = self.positions[&frame.name];
            Symbol {
                definition: Definition { name: frame.name.clone(), section, value, function: true },
                contract: Vec::new(),
            }
        })
    }
}

pub(crate) fn application(
    native: NativeCode,
    defined: Vec<(String, NativeCode)>,
    factory_entry_count: usize,
    imports: &BTreeMap<String, Vec<u8>>,
    prefix: &str,
    name: &str,
) -> Result<EmittedFunctions> {
    functions(Some((name.into(), native)), defined, factory_entry_count, imports, prefix)
}
pub(crate) fn module(
    defined: Vec<(String, NativeCode)>,
    factory_entry_count: usize,
    imports: &BTreeMap<String, Vec<u8>>,
    prefix: &str,
) -> Result<EmittedFunctions> {
    functions(None, defined, factory_entry_count, imports, prefix)
}
#[derive(Clone, Copy)]
#[repr(C)]
struct NativeTargetName { bytes: *const u8, length: usize }

impl NativeTargetName {
    const EMPTY: Self = Self { bytes: ptr::null(), length: 0 };

    fn string(value: &str) -> Self {
        Self { bytes: value.as_ptr(), length: value.len() }
    }

    unsafe fn text<'a>(self) -> &'a str {
        unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(self.bytes, self.length)) }
    }
}

#[repr(C)]
struct NativeTargetKey { first: NativeTargetName, second: NativeTargetName }

#[repr(u32)]
enum NativeTargetKind { Print, External, Function }

struct NativeImageBindings {
    section: usize,
    frame: usize,
    relocations: Vec<crate::native::Relocation>,
    calls: Vec<Option<usize>>,
}

#[repr(C)]
struct NativeObjectImage { section: usize, fields: usize, frame: usize, calls: usize }

#[repr(C)]
struct NativeObjectCall { offset: usize, direct: u32 }

#[repr(C)]
struct NativeObjectField {
    offset: usize,
    target: *const c_void,
    key: NativeTargetKey,
    kind: NativeTargetKind,
}

#[repr(u32)]
enum NativeTargetBinding { Missing, Local, Import }

#[repr(C)]
struct NativeObjectPlace { section: usize, binding: NativeTargetBinding }

#[repr(C)]
struct NativeTargetStorage { nodes: *mut MaybeUninit<[u64; 9]>, capacity: usize }

type WriteNativeHelper = unsafe extern "C" fn(*mut c_void, *const c_void, NativeTargetKey) -> usize;

#[repr(C)]
struct NativeObjectFixupHost {
    image: unsafe extern "C" fn(*const c_void, usize) -> NativeObjectImage,
    field: unsafe extern "C" fn(*const c_void, usize, usize) -> NativeObjectField,
    call_site: unsafe extern "C" fn(*const c_void, usize, usize) -> NativeObjectCall,
    record_call: unsafe extern "C" fn(*mut c_void, usize, usize, u32),
    reserve: unsafe extern "C" fn(*mut c_void, usize) -> NativeTargetStorage,
    print: WriteNativeHelper,
    external: WriteNativeHelper,
    function: unsafe extern "C" fn(*const c_void, *const c_void) -> NativeObjectPlace,
    section: unsafe extern "C" fn(*mut c_void, usize, usize, usize),
    symbol: unsafe extern "C" fn(*mut c_void, usize, usize, *const c_void),
}

struct NativeObjectFixups<'a> {
    images: &'a [NativeImageBindings],
    definitions: &'a BTreeMap<String, (usize, u32)>,
    imports: &'a BTreeMap<String, Vec<u8>>,
    sections: &'a mut Vec<Section>,
    frames: &'a mut Vec<Frame>,
    prefix: &'a str,
    nodes: Vec<MaybeUninit<[u64; 9]>>,
}

unsafe extern "C" fn native_image(context: *const c_void, index: usize) -> NativeObjectImage {
    let fixups = unsafe { &*context.cast::<NativeObjectFixups<'_>>() };
    let image = &fixups.images[index];
    NativeObjectImage {
        section: image.section, fields: image.relocations.len(), frame: image.frame, calls: image.calls.len(),
    }
}

unsafe extern "C" fn native_field(context: *const c_void, image: usize, index: usize) -> NativeObjectField {
    let fixups = unsafe { &*context.cast::<NativeObjectFixups<'_>>() };
    let field = &fixups.images[image].relocations[index];
    let symbol = ptr::from_ref(&field.target).cast();
    let empty = NativeTargetName::EMPTY;
    let (kind, target, first, second) = match &field.target {
        NativeSymbol::Print(scalar) => (
            NativeTargetKind::Print, symbol,
            NativeTargetName { bytes: ptr::from_ref(scalar).cast(), length: 1 }, empty,
        ),
        NativeSymbol::External(name) => (
            NativeTargetKind::External, symbol,
            NativeTargetName::string(&name.library), NativeTargetName::string(&name.symbol),
        ),
        NativeSymbol::Function(name) => (
            NativeTargetKind::Function, ptr::from_ref(name).cast(), NativeTargetName::string(name), empty,
        ),
    };
    NativeObjectField { offset: field.offset, target, key: NativeTargetKey { first, second }, kind }
}

unsafe extern "C" fn native_call_site(context: *const c_void, image: usize, index: usize) -> NativeObjectCall {
    let fixups = unsafe { &*context.cast::<NativeObjectFixups<'_>>() };
    match fixups.images[image].calls[index] {
        Some(offset) => NativeObjectCall { offset, direct: 1 },
        None => NativeObjectCall { offset: 0, direct: 0 },
    }
}

unsafe extern "C" fn record_object_call(context: *mut c_void, frame: usize, relocation: usize, direct: u32) {
    let fixups = unsafe { &mut *context.cast::<NativeObjectFixups<'_>>() };
    let call = if direct != 0 { Call::Reference { relocation, tail: false } } else { Call::Indirect };
    fixups.frames[frame].calls.push(call);
}

unsafe extern "C" fn reserve_native_targets(context: *mut c_void, count: usize) -> NativeTargetStorage {
    let fixups = unsafe { &mut *context.cast::<NativeObjectFixups<'_>>() };
    // B has initialized the first count nodes and owns their logical length.
    let nodes = &mut fixups.nodes;
    unsafe { nodes.set_len(count) };
    nodes.reserve(1);
    NativeTargetStorage { nodes: nodes.as_mut_ptr(), capacity: nodes.capacity() }
}

unsafe extern "C" fn write_native_thunk(
    context: *mut c_void, symbol: *const c_void, key: NativeTargetKey,
) -> usize {
    let fixups = unsafe { &mut *context.cast::<NativeObjectFixups<'_>>() };
    let symbol = unsafe { &*symbol.cast::<NativeSymbol>() };
    let library = unsafe { key.first.text() };
    let name = unsafe { key.second.text() };
    let import = Import {
        dll: library.to_owned(),
        name: if library == crate::application::RUNTIME_LIBRARY
            && ["blink_allocate_", "blink_run_", "blink_complete_"].iter().any(|prefix|
                name.strip_prefix(prefix).is_some_and(|index| index.parse::<usize>().is_ok())) {
            format!("{}_{}", fixups.prefix, name.strip_prefix("blink_").unwrap())
        } else {
            name.to_owned()
        },
    };
    let mut bytes = vec![0; 6];
    let encoded = unsafe { import_transfer(1, bytes.as_mut_ptr()) };
    bytes.truncate(encoded.length as usize);
    let calls = vec![Call::Reference { relocation: 0, tail: true }];
    let text = function(fixups.sections, fixups.frames, format!("{symbol:?}"), 0, calls,
        bytes, None, Some(Layout::ImportThunk));
    fixups.sections[text].relocations.push(Relocation {
        offset: encoded.field as usize, kind: 4, target: Target::Import(import),
    });
    text
}

unsafe extern "C" fn write_native_print(
    context: *mut c_void, symbol: *const c_void, key: NativeTargetKey,
) -> usize {
    let fixups = unsafe { &mut *context.cast::<NativeObjectFixups<'_>>() };
    let symbol = unsafe { &*symbol.cast::<NativeSymbol>() };
    let scalar = unsafe { *key.first.bytes.cast::<crate::ir::Scalar>() };
    let helper = print(scalar);
    let calls = (0..helper.patches.len())
        .map(|relocation| Call::Reference { relocation, tail: false }).collect();
    let text = function(fixups.sections, fixups.frames, format!("{symbol:?}"), helper.local,
        calls, helper.bytes, Some((helper.end, helper.unwind)), Some(Layout::Print(scalar)));
    fixups.sections[text].relocations.extend(helper.patches.into_iter()
        .map(|(offset, import)| Relocation { offset, kind: 4, target: Target::Import(import) }));
    text
}

unsafe extern "C" fn function_place(context: *const c_void, name: *const c_void) -> NativeObjectPlace {
    let fixups = unsafe { &*context.cast::<NativeObjectFixups<'_>>() };
    let name = unsafe { &*name.cast::<String>() };
    if let Some(&(section, _)) = fixups.definitions.get(name) {
        return NativeObjectPlace { section, binding: NativeTargetBinding::Local };
    }
    let binding = if fixups.imports.contains_key(name) {
        NativeTargetBinding::Import
    } else {
        NativeTargetBinding::Missing
    };
    NativeObjectPlace { section: 0, binding }
}

unsafe extern "C" fn fixup_section(context: *mut c_void, section: usize, offset: usize, target: usize) {
    let fixups = unsafe { &mut *context.cast::<NativeObjectFixups<'_>>() };
    let output = &mut fixups.sections[section];
    put64(&mut output.bytes, offset, 0);
    output.relocations.push(Relocation { offset, kind: 1, target: Target::Section(target, 0) });
}

unsafe extern "C" fn fixup_symbol(context: *mut c_void, section: usize, offset: usize, name: *const c_void) {
    let fixups = unsafe { &mut *context.cast::<NativeObjectFixups<'_>>() };
    let target = Target::Symbol(unsafe { &*name.cast::<String>() }.clone());
    fixups.sections[section].relocations.push(Relocation { offset, kind: 1, target });
}

const FIXUP_HOST: NativeObjectFixupHost = NativeObjectFixupHost {
    image: native_image,
    field: native_field,
    call_site: native_call_site,
    record_call: record_object_call,
    reserve: reserve_native_targets,
    print: write_native_print,
    external: write_native_thunk,
    function: function_place,
    section: fixup_section,
    symbol: fixup_symbol,
};

unsafe extern "C" {
    #[link_name = "bootstrap.coff::bind_native_object_fixups"]
    fn bind_native_object_fixups(context: *mut c_void, images: usize, host: NativeObjectFixupHost) -> *const c_void;
}

fn bind_object_targets(
    sections: &mut Vec<Section>,
    frames: &mut Vec<Frame>,
    images: &[NativeImageBindings],
    definitions: &BTreeMap<String, (usize, u32)>,
    imports: &BTreeMap<String, Vec<u8>>,
    prefix: &str,
) -> Result<()> {
    let mut fixups = NativeObjectFixups { images, definitions, imports, sections, frames, prefix, nodes: Vec::new() };
    let missing = unsafe { bind_native_object_fixups(ptr::from_mut(&mut fixups).cast(), images.len(), FIXUP_HOST) };
    if let Some(name) = unsafe { missing.cast::<String>().as_ref() } {
        return Err(format!("缺少模块函数接口 {name}").into());
    }
    Ok(())
}

#[repr(C)]
struct NativeObjectBody {
    section: usize,
    frame: usize,
    stack_bytes: u32,
    ready: u32,
}

#[repr(C)]
struct NativeObjectAssembly {
    first_factory_frame: usize,
    stack_bytes: u32,
    ready: u32,
}

#[repr(C)]
struct NativeObjectBodyHost {
    entry: unsafe extern "C" fn(*mut c_void) -> NativeObjectBody,
    body: unsafe extern "C" fn(*mut c_void) -> NativeObjectBody,
    factory: unsafe extern "C" fn(*mut c_void, usize, usize),
}

unsafe extern "C" {
    #[link_name = "bootstrap.coff::assemble_native_object"]
    fn assemble_native_object(context: *mut c_void, functions: usize, factories: usize,
        application: u32, host: NativeObjectBodyHost) -> NativeObjectAssembly;
}

struct ObjectEmission {
    application: Option<(String, NativeCode)>,
    defined: std::vec::IntoIter<(String, NativeCode)>,
    sections: Vec<Section>,
    frames: Vec<Frame>,
    images: Vec<NativeImageBindings>,
    symbols: BTreeMap<String, (usize, u32)>,
    factory_entries: Vec<Relocation>,
    main: Option<usize>,
    error: Option<std::num::TryFromIntError>,
}

impl ObjectEmission {
    fn emit_body(&mut self, name: String, code: NativeCode) -> NativeObjectBody {
        let end = match u32::try_from(code.function_end) {
            Ok(end) => end,
            Err(error) => {
                self.error = Some(error);
                return NativeObjectBody { section: 0, frame: 0, stack_bytes: 0, ready: 0 };
            }
        };
        let frame = self.frames.len();
        let layout = code.tail_regions.map(|tails| Layout::Function {
            tails, references: code.tail_references, sources: code.sources,
        });
        let section = function(&mut self.sections, &mut self.frames, name, code.stack_bytes,
            Vec::with_capacity(code.calls.len()), code.bytes, Some((end, code.unwind)), layout);
        self.images.push(NativeImageBindings { section, frame, relocations: code.relocations, calls: code.calls });
        NativeObjectBody { section, frame, stack_bytes: code.stack_bytes, ready: 1 }
    }
}

unsafe extern "C" fn emit_application_entry(context: *mut c_void) -> NativeObjectBody {
    let output = unsafe { &mut *context.cast::<ObjectEmission>() };
    let (name, native) = output.application.take().unwrap();
    let mut bytes = vec![0; 17];
    let layout = unsafe { application_entry(bytes.as_mut_ptr()) };
    bytes.truncate(layout.length as usize);
    let calls = vec![
        Call::Reference { relocation: 0, tail: false },
        Call::Reference { relocation: 1, tail: false },
    ];
    let unwind = unwind_info(layout.prolog as u8, &[UnwindOperation::allocate(layout.prolog as u8, layout.frame)]);
    let entry = function(&mut output.sections, &mut output.frames, "mainCRTStartup".into(), layout.frame,
        calls, bytes, Some((layout.length, unwind)), Some(Layout::Startup));
    let main = output.emit_body(format!("entry {name}"), native);
    if main.ready != 0 {
        output.sections[entry].relocations.extend([
            Relocation { offset: layout.main_field as usize, kind: 4, target: Target::Section(main.section, 0) },
            Relocation { offset: layout.exit_field as usize, kind: 4, target: Target::Import(kernel("ExitProcess")) },
        ]);
        output.main = Some(main.section);
    }
    main
}

unsafe extern "C" fn emit_defined_body(context: *mut c_void) -> NativeObjectBody {
    let output = unsafe { &mut *context.cast::<ObjectEmission>() };
    let (name, code) = output.defined.next().unwrap();
    let body = output.emit_body(name.clone(), code);
    if body.ready != 0 {
        output.symbols.insert(name, (body.section, 0));
    }
    body
}

unsafe extern "C" fn emit_factory_entry(context: *mut c_void, offset: usize, section: usize) {
    let output = unsafe { &mut *context.cast::<ObjectEmission>() };
    output.factory_entries.push(Relocation { offset, kind: 1, target: Target::Section(section, 0) });
}

fn functions(
    native: Option<(String, NativeCode)>,
    defined: Vec<(String, NativeCode)>,
    factory_entry_count: usize,
    imports: &BTreeMap<String, Vec<u8>>,
    prefix: &str,
) -> Result<EmittedFunctions> {
    let count = defined.len();
    let application = u32::from(native.is_some());
    let mut output = ObjectEmission {
        application: native, defined: defined.into_iter(), sections: Vec::new(), frames: Vec::new(),
        images: Vec::new(), symbols: BTreeMap::new(), factory_entries: Vec::with_capacity(factory_entry_count),
        main: None, error: None,
    };
    let assembly = unsafe { assemble_native_object(ptr::from_mut(&mut output).cast(), count, factory_entry_count,
        application, NativeObjectBodyHost {
            entry: emit_application_entry, body: emit_defined_body, factory: emit_factory_entry,
        })
    };
    if assembly.ready == 0 {
        return Err(output.error.unwrap().into());
    }
    bind_object_targets(&mut output.sections, &mut output.frames, &output.images, &output.symbols, imports, prefix)?;
    if let Some(main) = output.main {
        output.symbols.entry("main".into()).or_insert((main, 0));
    }
    Ok(EmittedFunctions {
        sections: output.sections.into_iter().map(Section::initialized).collect(),
        positions: output.symbols, stack: output.frames, factory_entries: output.factory_entries,
        stack_bytes: assembly.stack_bytes, first_factory_frame: assembly.first_factory_frame,
    })
}
