//! 应用编译产物：入口、标准输出、导入跳板和展开信息都在编译阶段生成。
use super::{Definition, Import, Relocation, Result, Section, SectionData, Symbol, Target, stack::{Frame, Call}};
use crate::native::{NativeCode, NativeSymbol};
use super::coff::facts::observations::Layout;
use std::{collections::BTreeMap, ffi::c_void, mem, ptr};

#[repr(C)]
struct RuntimeFunctionFields {
    begin: u32,
    end: u32,
    unwind: u32,
    relocation: u32,
}

#[repr(C)]
pub(crate) struct NativeFunctionPlan {
    text_flags: u32,
    unwind_flags: u32,
    pdata: usize,
    xdata: usize,
    fields: RuntimeFunctionFields,
}

unsafe extern "C" {
    #[link_name = "bootstrap.object_emit::function_sections"]
    fn plan_function(text: usize, end: u32, unwind: u32, record: *mut u8) -> NativeFunctionPlan;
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
    let (end, unwind) = unwind.map_or((0, None), |(end, bytes)| (end, Some(bytes)));
    let mut record = [0; 12];
    let plan = unsafe { plan_function(sections.len(), end, u32::from(unwind.is_some()), record.as_mut_ptr()) };
    append_sections(sections, bytes, unwind, record, plan, layout)
}

pub(crate) fn append_sections(
    sections: &mut Vec<Section>,
    bytes: Vec<u8>,
    unwind: Option<Vec<u8>>,
    record: [u8; 12],
    plan: NativeFunctionPlan,
    layout: Option<Layout>,
) -> usize {
    let text = sections.len();
    sections.push(Section {
        name: ".text".into(), bytes, flags: plan.text_flags,
        relocations: Vec::new(), associated: Vec::new(), layout,
    });
    if let Some(unwind) = unwind {
        sections[text].associated = vec![plan.pdata, plan.xdata];
        let fields = plan.fields;
        sections.push(Section {
            name: ".pdata".into(), bytes: record.to_vec(), flags: plan.unwind_flags,
            relocations: [(fields.begin, text), (fields.end, text), (fields.unwind, plan.xdata)].into_iter()
                .map(|(offset, section)| Relocation {
                    offset: offset as usize,
                    kind: fields.relocation as u16,
                    target: Target::Section(section, 0),
                }).collect(),
            associated: Vec::new(), layout: None,
        });
        sections.push(Section {
            name: ".xdata".into(), bytes: unwind, flags: plan.unwind_flags,
            relocations: Vec::new(), associated: Vec::new(), layout: None,
        });
    }
    text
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

#[repr(C)]
struct HelperStorage {
    code: *mut u8,
    unwind: *mut u8,
    record: *mut u8,
}

#[repr(C)]
struct HelperPatch {
    offset: usize,
    relocation: u32,
    target: u32,
    tail: u32,
    renamed: u32,
    dll: NativeTargetName,
    prefix: NativeTargetName,
    name: NativeTargetName,
}

#[repr(C)]
struct HelperHost {
    reserve: unsafe extern "C" fn(*mut c_void, u32, u32) -> HelperStorage,
    patch: unsafe extern "C" fn(*mut c_void, HelperPatch),
}

#[repr(C)]
struct HelperShape {
    code: u32,
    unwind: u32,
    local: u32,
    sections: NativeFunctionPlan,
}

struct PendingPatch {
    offset: usize,
    kind: u16,
    import: Option<Import>,
    tail: bool,
}

#[derive(Default)]
struct GeneratedCode {
    bytes: Vec<u8>,
    unwind: Vec<u8>,
    record: [u8; 12],
    patches: Vec<PendingPatch>,
}

impl GeneratedCode {
    fn publish(
        mut self,
        sections: &mut Vec<Section>,
        frames: &mut Vec<Frame>,
        name: String,
        layout: Layout,
        shape: HelperShape,
    ) -> (usize, Vec<PendingPatch>) {
        unsafe {
            self.bytes.set_len(shape.code as usize);
            self.unwind.set_len(shape.unwind as usize);
        }
        let unwind = (shape.unwind != 0).then_some(self.unwind);
        let text = append_sections(sections, self.bytes, unwind, self.record, shape.sections, Some(layout));
        let calls = self.patches.iter().enumerate().map(|(relocation, patch)| Call::Reference {
            relocation, tail: patch.tail,
        }).collect();
        frames.push(Frame { name, coff: Some((text, 0)), local: shape.local, calls });
        (text, self.patches)
    }
}

fn helper_relocations(patches: Vec<PendingPatch>, main: usize) -> impl Iterator<Item = Relocation> {
    patches.into_iter().map(move |patch| Relocation {
        offset: patch.offset,
        kind: patch.kind,
        target: patch.import.map_or(Target::Section(main, 0), Target::Import),
    })
}

unsafe extern "C" fn reserve_generated(context: *mut c_void, code: u32, unwind: u32) -> HelperStorage {
    let output = unsafe { &mut *context.cast::<GeneratedCode>() };
    output.bytes = Vec::with_capacity(code as usize);
    output.unwind = Vec::with_capacity(unwind as usize);
    HelperStorage {
        code: output.bytes.as_mut_ptr(), unwind: output.unwind.as_mut_ptr(),
        record: output.record.as_mut_ptr(),
    }
}

unsafe extern "C" fn store_generated_patch(context: *mut c_void, patch: HelperPatch) {
    let output = unsafe { &mut *context.cast::<GeneratedCode>() };
    let import = (patch.target != 0).then(|| {
        let name = unsafe { patch.name.text() };
        let name = if patch.renamed != 0 {
            let prefix = unsafe { patch.prefix.text() };
            format!("{prefix}_{name}")
        } else {
            name.to_owned()
        };
        Import { dll: unsafe { patch.dll.text() }.to_owned(), name }
    });
    output.patches.push(PendingPatch {
        offset: patch.offset, kind: patch.relocation as u16, import, tail: patch.tail != 0,
    });
}

#[repr(u32)]
enum NativeTargetKind { Print, External, Function }

struct NativeImageBindings {
    section: usize,
    frame: usize,
    relocations: Vec<crate::native::Relocation>,
    calls: Vec<Option<usize>>,
}

#[repr(C)]
struct NativeObjectImage { section: usize, fields: usize, frame: usize, calls: usize, code: *mut u8 }

#[repr(C)]
struct NativeObjectCall { offset: usize, direct: bool }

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
struct NativeObjectFixupHost {
    image: unsafe extern "C" fn(*mut c_void, usize) -> NativeObjectImage,
    field: unsafe extern "C" fn(*const c_void, usize, usize) -> NativeObjectField,
    call_site: unsafe extern "C" fn(*const c_void, usize, usize) -> NativeObjectCall,
    record_call: unsafe extern "C" fn(*mut c_void, usize, usize, bool),
    helper: HelperHost,
    publish: unsafe extern "C" fn(*mut c_void, *mut c_void, *const c_void, HelperShape),
    function: unsafe extern "C" fn(*const c_void, *const c_void) -> NativeObjectPlace,
    section: unsafe extern "C" fn(*mut c_void, usize, usize, u16, usize),
    symbol: unsafe extern "C" fn(*mut c_void, usize, usize, u16, *const c_void),
}

struct NativeObjectFixups<'a> {
    images: &'a [NativeImageBindings],
    definitions: &'a BTreeMap<String, (usize, u32)>,
    imports: &'a BTreeMap<String, Vec<u8>>,
    sections: &'a mut Vec<Section>,
    frames: &'a mut Vec<Frame>,
}

unsafe extern "C" fn native_image(context: *mut c_void, index: usize) -> NativeObjectImage {
    let fixups = unsafe { &mut *context.cast::<NativeObjectFixups<'_>>() };
    let image = &fixups.images[index];
    NativeObjectImage {
        section: image.section, fields: image.relocations.len(), frame: image.frame, calls: image.calls.len(),
        code: fixups.sections[image.section].bytes.as_mut_ptr(),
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
        Some(offset) => NativeObjectCall { offset, direct: true },
        None => NativeObjectCall { offset: 0, direct: false },
    }
}

unsafe extern "C" fn record_object_call(context: *mut c_void, frame: usize, relocation: usize, direct: bool) {
    let fixups = unsafe { &mut *context.cast::<NativeObjectFixups<'_>>() };
    let call = if direct { Call::Reference { relocation, tail: false } } else { Call::Indirect };
    fixups.frames[frame].calls.push(call);
}

unsafe extern "C" fn publish_native_helper(
    context: *mut c_void, storage: *mut c_void, symbol: *const c_void, shape: HelperShape,
) {
    let fixups = unsafe { &mut *context.cast::<NativeObjectFixups<'_>>() };
    let symbol = unsafe { &*symbol.cast::<NativeSymbol>() };
    let layout = match symbol {
        NativeSymbol::Print(scalar) => Layout::Print(*scalar),
        _ => Layout::ImportThunk,
    };
    let generated = unsafe { mem::take(&mut *storage.cast::<GeneratedCode>()) };
    let (text, patches) = generated.publish(fixups.sections, fixups.frames, format!("{symbol:?}"), layout, shape);
    fixups.sections[text].relocations.extend(helper_relocations(patches, 0));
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

unsafe extern "C" fn fixup_section(context: *mut c_void, section: usize, offset: usize, kind: u16, target: usize) {
    let fixups = unsafe { &mut *context.cast::<NativeObjectFixups<'_>>() };
    let output = &mut fixups.sections[section];
    output.relocations.push(Relocation { offset, kind, target: Target::Section(target, 0) });
}

unsafe extern "C" fn fixup_symbol(context: *mut c_void, section: usize, offset: usize, kind: u16, name: *const c_void) {
    let fixups = unsafe { &mut *context.cast::<NativeObjectFixups<'_>>() };
    let target = Target::Symbol(unsafe { &*name.cast::<String>() }.clone());
    fixups.sections[section].relocations.push(Relocation { offset, kind, target });
}

const HELPER_HOST: HelperHost = HelperHost { reserve: reserve_generated, patch: store_generated_patch };

const FIXUP_HOST: NativeObjectFixupHost = NativeObjectFixupHost {
    image: native_image,
    field: native_field,
    call_site: native_call_site,
    record_call: record_object_call,
    helper: HELPER_HOST,
    publish: publish_native_helper,
    function: function_place,
    section: fixup_section,
    symbol: fixup_symbol,
};

unsafe extern "C" {
    #[link_name = "bootstrap.object_emit::bind_native_object_fixups"]
    fn bind_native_object_fixups(context: *mut c_void, images: usize, section: usize, storage: *mut c_void,
        prefix: NativeTargetName,
        runtime: NativeTargetName, host: NativeObjectFixupHost) -> *const c_void;
}

fn bind_object_targets(
    sections: &mut Vec<Section>,
    frames: &mut Vec<Frame>,
    images: &[NativeImageBindings],
    definitions: &BTreeMap<String, (usize, u32)>,
    imports: &BTreeMap<String, Vec<u8>>,
    prefix: &str,
) -> Result<()> {
    let first_helper = sections.len();
    let mut generated = GeneratedCode::default();
    let mut fixups = NativeObjectFixups { images, definitions, imports, sections, frames };
    let missing = unsafe {
        bind_native_object_fixups(ptr::from_mut(&mut fixups).cast(), images.len(), first_helper, ptr::from_mut(&mut generated).cast(),
            NativeTargetName::string(prefix), NativeTargetName::string(crate::application::RUNTIME_LIBRARY), FIXUP_HOST)
    };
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
    entry: unsafe extern "C" fn(*mut c_void, *mut c_void, HelperShape) -> NativeObjectBody,
    body: unsafe extern "C" fn(*mut c_void) -> NativeObjectBody,
    factory: unsafe extern "C" fn(*mut c_void, usize, u16, usize),
}

unsafe extern "C" {
    #[link_name = "bootstrap.object_emit::assemble_native_object"]
    fn assemble_native_object(context: *mut c_void, functions: usize, factories: usize,
        application: u32, storage: *mut c_void, helper: HelperHost, host: NativeObjectBodyHost) -> NativeObjectAssembly;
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

unsafe extern "C" fn emit_application_entry(context: *mut c_void, storage: *mut c_void, shape: HelperShape) -> NativeObjectBody {
    let output = unsafe { &mut *context.cast::<ObjectEmission>() };
    let (name, native) = output.application.take().unwrap();
    let generated = unsafe { mem::take(&mut *storage.cast::<GeneratedCode>()) };
    let (entry, patches) = generated.publish(&mut output.sections, &mut output.frames,
        "mainCRTStartup".into(), Layout::Startup, shape);
    let main = output.emit_body(format!("entry {name}"), native);
    if main.ready != 0 {
        output.sections[entry].relocations.extend(helper_relocations(patches, main.section));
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

unsafe extern "C" fn emit_factory_entry(context: *mut c_void, offset: usize, kind: u16, section: usize) {
    let output = unsafe { &mut *context.cast::<ObjectEmission>() };
    output.factory_entries.push(Relocation { offset, kind, target: Target::Section(section, 0) });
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
    let mut generated = GeneratedCode::default();
    let assembly = unsafe { assemble_native_object(ptr::from_mut(&mut output).cast(), count, factory_entry_count,
        application, ptr::from_mut(&mut generated).cast(), HELPER_HOST, NativeObjectBodyHost {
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
