//! B owns this link's definition tree, section queue, resource closure and remapping.
//! Original Rust objects and libraries supply typed fields directly to B-owned selection rows.
use super::{EntryPlan, EntryProduct, Inputs, LibraryBinding, Result, Roots, Selected, Selection, Source, resource_object};
use crate::{native::ModuleName, object::{self, Object, Kind, Target, Library, ReadSection}};
use super::{ImportBytes as Bytes, ResourceLocal as LocalView, ResourceRuntime as RuntimeView};
use std::{ffi::c_void, marker::PhantomData};
#[derive(Clone,Copy)]#[repr(C)]
struct ObjectView {
    kind:u64,name:Bytes,section_start:u64,section_count:u64,symbol_start:u64,symbol_count:u64,
    import_start:u64,import_count:u64,export_start:u64,export_count:u64,code_start:u64,code_count:u64,
    frame_start:u64,frame_count:u64,prefix:Bytes,archive:u64,has_resources:u64,selected:u64,active_archive:u64,keep_archive:u64,borrowed:u64,stack_bytes:u64,
    relocation_start:u64,relocation_count:u64,
}
#[derive(Clone,Copy)]#[repr(C)]
struct SectionView {owner:u64,flags:u64,associated:*const usize,associated_count:u64,relocation_start:u64,relocation_count:u64,live:u64,mapping:u64}
#[derive(Clone,Copy)]#[repr(C)]
struct RelocationView {kind:u64,section:u64,name:Bytes,dll:Bytes,rewrite:u64}
#[derive(Clone,Copy)]#[repr(C)]
struct SymbolView {name:Bytes,contract:Bytes,owner:u64,section:u64,keep:u64}
#[derive(Clone,Copy)]#[repr(C)]
struct ImportView {name:Bytes,contract:Bytes}
#[derive(Clone,Copy)]#[repr(C)]
struct ExportView {name:Bytes,keep:u64}
#[derive(Clone,Copy)]#[repr(C)]
struct FrameView {section:u64,present:u64,keep:u64,mapping:u64}
#[repr(C)]
pub(crate) struct RootBindings<'a> {
    rows: *const c_void,
    count: u64,
    owner: PhantomData<&'a [u8]>,
}
impl Drop for RootBindings<'_> {
    fn drop(&mut self) {
        unsafe { release_root_contracts(self.rows) };
    }
}
#[repr(C)]
struct RootBinding<'a> {
    roots: RootBindings<'a>,
    missing: Bytes,
}
#[repr(u32)]
#[expect(dead_code, reason = "contract decoding in Blink produces these results")]
enum WireRootStatus { Ready, Overflow, Truncated, InvalidName, Duplicate, Trailing }

#[repr(C)]
struct WireRootBinding<'a> {
    binding: RootBinding<'a>,
    diagnostic: Bytes,
    status: WireRootStatus,
}

impl<'a> RootBinding<'a> {
    fn into_roots(self) -> std::result::Result<RootBindings<'a>, String> {
        if self.missing.bytes.is_null() {
            Ok(self.roots)
        } else {
            Err(format!("缺少模块函数接口 {}", text(&self.missing)))
        }
    }
}

unsafe extern "C" {
    #[link_name = "bootstrap.entry_contracts::bind_wire_root_contracts"]
    fn bind_wire_roots<'a>(names: *const ModuleName<'a>, count: u64, input: Bytes,
        valid_text: unsafe extern "C" fn(Bytes) -> u32) -> WireRootBinding<'a>;
    #[link_name = "bootstrap.native_select::bind_root_contracts"]
    fn bind_native_roots<'a>(names: *const ModuleName<'a>, count: u64, context: *const c_void,
        lookup: unsafe extern "C" fn(*const c_void, Bytes) -> Bytes) -> RootBinding<'a>;
    #[link_name = "bootstrap.native_select::release_root_contracts"]
    fn release_root_contracts(rows: *const c_void);
}

unsafe extern "C" fn lookup_contract<'a, F>(context: *const c_void, name: Bytes) -> Bytes
where
    F: Fn(&str) -> Option<&'a [u8]>,
{
    let lookup = unsafe { &*context.cast::<F>() };
    lookup(text(&name)).map_or(Bytes { bytes: std::ptr::null(), length: 0 }, borrowed)
}

pub(crate) fn bind_root_contracts<'a, F>(
    names: &[ModuleName<'a>], lookup: F,
) -> std::result::Result<RootBindings<'a>, String>
where
    F: Fn(&str) -> Option<&'a [u8]>,
{
    let binding = unsafe {
        bind_native_roots(names.as_ptr(), names.len() as u64, std::ptr::from_ref(&lookup).cast(), lookup_contract::<F>)
    };
    binding.into_roots()
}

unsafe extern "C" fn valid_contract_name(bytes: Bytes) -> u32 {
    let bytes = unsafe { std::slice::from_raw_parts(bytes.bytes, bytes.length as usize) };
    u32::from(std::str::from_utf8(bytes).is_ok())
}

pub(super) fn bind_wire_root_contracts<'a>(names: &[ModuleName<'a>], contracts: &'a [u8]) -> Result<RootBindings<'a>> {
    let result = unsafe { bind_wire_roots(names.as_ptr(), names.len() as u64, borrowed(contracts), valid_contract_name) };
    match result.status {
        WireRootStatus::Ready => Ok(result.binding.into_roots()?),
        WireRootStatus::Overflow => Err("模块接口长度溢出".into()),
        WireRootStatus::Truncated => Err("模块接口被截断".into()),
        WireRootStatus::InvalidName => {
            let bytes = unsafe { std::slice::from_raw_parts(result.diagnostic.bytes, result.diagnostic.length as usize) };
            Err(std::str::from_utf8(bytes).unwrap_err().into())
        }
        WireRootStatus::Duplicate => Err(format!("duplicate CPU entry contract {}", text(&result.diagnostic)).into()),
        WireRootStatus::Trailing => Err("模块接口有未消费内容".into()),
    }
}

#[repr(C)]
struct View {
    objects:*mut ObjectView,object_count:u64,sections:*mut SectionView,section_count:u64,
    relocations:*mut RelocationView,symbols:*mut SymbolView,symbol_count:u64,imports:*mut ImportView,
    exports:*mut ExportView,code:*mut Bytes,frames:*mut FrameView,
    runtime:*mut RuntimeView,runtime_count:u64,library_count:u64,
}
#[derive(Clone,Copy)]#[repr(C)]
struct Params {native_mode:u64,roots:*const c_void,root_count:u64,types:u64,programs:u64,runtime_library:Bytes}
#[repr(u32)]
enum AppendStatus { Unchanged, Appended, Failed }
#[derive(Clone,Copy)]#[repr(C)]
struct ResourceRequest {runtime:*const RuntimeView,runtime_count:u64,locals:*const LocalView,local_count:u64,types:u64,programs:u64}
#[repr(C)]
#[derive(Clone,Copy)]
struct LocalSlots {rows:*const LocalView,count:u64}
impl LocalSlots {
    fn target(&self, view: &RelocationView) -> Option<Target> {
        if view.rewrite == 0 {
            return None;
        }
        let slot = unsafe { &*self.rows.add((view.rewrite - 1) as usize) };
        Some(Target::Symbol(text(&slot.slot).to_owned()))
    }
}
#[repr(C)]
struct SelectionResult {error:u64,name:Bytes,owner:Bytes,entry:u64,plan:EntryPlan,slots:LocalSlots}
#[repr(C)]
struct SelectionProduct { result: SelectionResult, view: View }
impl Drop for SelectionProduct {
    fn drop(&mut self) {
        unsafe { release_selection(self); }
    }
}

#[repr(C)]
struct SelectionInput {
    objects: u64,
    libraries: u64,
    runtime: u64,
}

#[repr(C)]
struct SelectionHost {
    object: unsafe extern "C" fn(*const c_void, u64) -> ObjectView,
    rows: unsafe extern "C" fn(*const c_void, u64, &ObjectView, &View),
    runtime: unsafe extern "C" fn(*const c_void, u64) -> Bytes,
    extract: unsafe extern "C" fn(*mut c_void, u64, Bytes) -> AppendStatus,
    archive: unsafe extern "C" fn(*mut c_void, u64) -> u64,
    resources: unsafe extern "C" fn(*mut c_void, &View, ResourceRequest) -> AppendStatus,
}

unsafe extern "C" {
    #[link_name = "bootstrap.native_select::choose"]
    fn choose(input: SelectionInput, params: Params, context: *mut c_void, host: SelectionHost) -> SelectionProduct;
    #[link_name = "bootstrap.native_select::release_selection"]
    fn release_selection(product: &SelectionProduct);
}
fn borrowed(bytes:&[u8])->Bytes {Bytes{bytes:bytes.as_ptr(),length:bytes.len() as u64}}
fn text(bytes:&Bytes)->&str {unsafe{std::str::from_utf8_unchecked(std::slice::from_raw_parts(bytes.bytes,bytes.length as usize))}}
struct Context<'a, Payload> {
    sources: Vec<Source<'a, Payload>>,
    libraries: Vec<Library>,
    stack_output: bool,
    error: Option<Box<dyn std::error::Error>>,
}

impl<'a, Payload> Context<'a, Payload> {
    fn append_result(&mut self, result: Result<Option<Object<Payload>>>) -> AppendStatus {
        match result {
            Ok(Some(object)) => {
                self.sources.push(Source::Owned(object));
                AppendStatus::Appended
            }
            Ok(None) => AppendStatus::Unchanged,
            Err(error) => {
                self.error = Some(error);
                AppendStatus::Failed
            }
        }
    }
}

fn describe_object<Payload>(object: &Object<Payload>, is_borrowed: bool, stack_output: bool) -> ObjectView {
    let (kind, stack_bytes) = match object.kind {
        Kind::Module { stack_bytes, .. } => (0, stack_bytes),
        Kind::Application { stack_bytes } => (1, stack_bytes),
        Kind::Library { .. } => (2, 0),
    };
    let archive = object.archive.as_ref();
    let resources = archive.and_then(|archive| archive.resources.as_ref());
    ObjectView {
        kind,
        name: Bytes::new(&object.name),
        section_start: 0,
        section_count: object.sections.len() as u64,
        symbol_start: 0,
        symbol_count: object.symbols.len() as u64,
        import_start: 0,
        import_count: object.imports.len() as u64,
        export_start: 0,
        export_count: archive.map_or(0, |archive| archive.exports.len() as u64),
        code_start: 0,
        code_count: resources.map_or(0, |resources| resources.code.len() as u64),
        frame_start: 0,
        frame_count: if stack_output { object.stack.len() as u64 } else { 0 },
        prefix: resources.map_or_else(|| Bytes::new(""), |resources| Bytes::new(&resources.prefix)),
        archive: u64::from(archive.is_some()),
        has_resources: u64::from(resources.is_some()),
        selected: 0,
        active_archive: 0,
        keep_archive: 0,
        borrowed: u64::from(is_borrowed),
        stack_bytes: u64::from(stack_bytes),
        relocation_start: 0,
        relocation_count: object.sections.iter().map(|section| section.relocations.len() as u64).sum(),
    }
}

unsafe extern "C" fn object_view<Payload>(context: *const c_void, index: u64) -> ObjectView {
    let context = unsafe { &*context.cast::<Context<'_, Payload>>() };
    match &context.sources[index as usize] {
        Source::Owned(object) => describe_object(object, false, context.stack_output),
        Source::Borrowed(object) => describe_object(object, true, context.stack_output),
    }
}

unsafe fn write_object_rows<Payload>(object: &Object<Payload>, index: u64, row: &ObjectView, view: &View) {
    let empty = Bytes::new("");
    let mut relocation_index = row.relocation_start as usize;
    for (offset, section) in object.sections.iter().enumerate() {
        let section_row = SectionView {
            owner: index, flags: section.flags.into(), associated: section.associated.as_ptr(),
            associated_count: section.associated.len() as u64,
            relocation_start: relocation_index as u64, relocation_count: section.relocations.len() as u64,
            live: 0, mapping: 0,
        };
        unsafe { view.sections.add(row.section_start as usize + offset).write(section_row); }
        for relocation in &section.relocations {
            let (kind, section, name, dll) = match &relocation.target {
                Target::Section(section, _) => (0, *section as u64, empty, empty),
                Target::Symbol(name) => (1, 0, Bytes::new(name), empty),
                Target::Import(import) => (2, 0, Bytes::new(&import.name), Bytes::new(&import.dll)),
            };
            unsafe { view.relocations.add(relocation_index).write(RelocationView { kind, section, name, dll, rewrite: 0 }); }
            relocation_index += 1;
        }
    }
    for (offset, symbol) in object.symbols.iter().enumerate() {
        let value = SymbolView {
            name: Bytes::new(&symbol.definition.name), contract: borrowed(&symbol.contract),
            owner: index, section: symbol.definition.section as u64, keep: 0,
        };
        unsafe { view.symbols.add(row.symbol_start as usize + offset).write(value); }
    }
    for (offset, (name, contract)) in object.imports.iter().enumerate() {
        let value = ImportView { name: Bytes::new(name), contract: borrowed(contract) };
        unsafe { view.imports.add(row.import_start as usize + offset).write(value); }
    }
    if let Some(archive) = &object.archive {
        let keep = u64::from(row.kind != 0);
        for (offset, name) in archive.exports.iter().enumerate() {
            unsafe { view.exports.add(row.export_start as usize + offset).write(ExportView { name: Bytes::new(name), keep }); }
        }
        if let Some(res) = &archive.resources {
            for (offset, name) in res.code.iter().enumerate() {
                unsafe { view.code.add(row.code_start as usize + offset).write(Bytes::new(name)); }
            }
        }
    }
    for (index, frame) in object.stack.iter().take(row.frame_count as usize).enumerate() {
        let value = FrameView {
            section: frame.coff.map_or(0, |(section, _)| section as u64),
            present: u64::from(frame.coff.is_some()), keep: 0, mapping: 0,
        };
        unsafe { view.frames.add(row.frame_start as usize + index).write(value); }
    }
}

unsafe extern "C" fn object_rows<Payload>(context: *const c_void, index: u64, row: &ObjectView, view: &View) {
    let context = unsafe { &*context.cast::<Context<'_, Payload>>() };
    unsafe {
        match &context.sources[index as usize] {
            Source::Owned(object) => write_object_rows(object, index, row, view),
            Source::Borrowed(object) => write_object_rows(object, index, row, view),
        }
    }
}

unsafe extern "C" fn runtime_name(_: *const c_void, index: u64) -> Bytes {
    Bytes::new(crate::resource::MODULE_RUNTIME_SYMBOLS[index as usize])
}

unsafe fn row_slice<'a, T>(rows: *const T, start: u64, count: u64) -> &'a [T] {
    if count == 0 { return &[]; }
    unsafe { std::slice::from_raw_parts(rows.add(start as usize), count as usize) }
}

impl View {
    fn selected_relocations(&self, row: SectionView) -> &[RelocationView] {
        unsafe { row_slice(self.relocations, row.relocation_start, row.relocation_count) }
    }

    fn materialize<'a, Payload>(
        &self, source: Source<'a, Payload>, row: ObjectView,
        borrowed: &impl Fn(&'a Vec<u8>) -> Payload, write_coff: bool, slots: &LocalSlots,
    ) -> Selected<Payload> {
        let sections = unsafe { row_slice(self.sections, row.section_start, row.section_count) };
        let symbols = unsafe { row_slice(self.symbols, row.symbol_start, row.symbol_count) };
        let mut object=match source {
            Source::Owned(object) => {
                let Object { name, kind, sections: input, symbols: declared, archive, mut stack, .. } = object;
                let sections = input.into_iter().zip(sections).filter_map(|(mut section, &row)| {
                    if row.live == 0 { return None; }
                    // MSVC consumes the same edges when writing the selected COFF.
                    if write_coff {
                        for index in &mut section.associated {
                            *index = sections[*index].mapping as usize;
                        }
                    } else {
                        section.associated = Vec::new();
                    }
                    for (relocation, view) in section.relocations.iter_mut().zip(self.selected_relocations(row)) {
                        if let Some(target) = slots.target(view) {
                            relocation.target = target;
                        } else if let Target::Section(index, _) = &mut relocation.target {
                            *index = view.section as usize;
                        }
                    }
                    Some(section)
                }).collect();
                let definitions = declared.into_iter().zip(symbols).filter_map(|(symbol, row)| {
                    if row.keep == 0 { return None; }
                    let mut definition = symbol.definition;
                    definition.section = row.section as usize;
                    Some(definition)
                }).collect();
                if row.frame_count == 0 {
                    stack = Vec::new();
                } else {
                    let frames = unsafe { row_slice(self.frames, row.frame_start, row.frame_count) };
                    let mut index = 0;
                    stack.retain_mut(|frame| {
                        let view = frames[index];
                        index += 1;
                        if view.keep == 0 { return false; }
                        if let Some((section, _)) = &mut frame.coff {
                            *section = view.mapping as usize;
                        }
                        true
                    });
                }
                let library = match kind {
                    Kind::Library { header, binding, prefix } => Some(LibraryBinding { header, binding, prefix }),
                    _ => None,
                };
                Selected { name, library, sections, definitions, archive, stack }
            }
            Source::Borrowed(object)=>Selected{
                name:object.name.clone(),library:None,
                sections: object.sections.iter().zip(sections).filter_map(|(section, &row)| {
                    if row.live == 0 { return None; }
                    let relocations = section.relocations.iter().zip(self.selected_relocations(row))
                        .map(|(relocation, view)| {
                            let target = slots.target(view).unwrap_or_else(|| match &relocation.target {
                                Target::Section(_, value) => Target::Section(view.section as usize, *value),
                                Target::Symbol(name) => Target::Symbol(name.clone()),
                                Target::Import(import) => Target::Import(import.clone()),
                            });
                            object::Relocation { offset: relocation.offset, kind: relocation.kind, target }
                        }).collect();
                    Some(object::Section {
                        name: section.name.clone(),
                        bytes: section.bytes.as_ref().map(borrowed),
                        flags: section.flags,
                        associated: Vec::new(),
                        #[cfg(feature = "compiler")]
                        layout: None,
                        relocations,
                    })
                }).collect(),
                definitions: object.symbols.iter().zip(symbols).filter(|(_, row)| row.keep != 0)
                    .map(|(symbol, row)| {
                        let mut definition = symbol.definition.clone();
                        definition.section = row.section as usize;
                        definition
                    }).collect(),
                archive: None, stack: Vec::new(),
            },
        };
        if row.keep_archive==0{object.archive=None;}else if let Some(archive)=&mut object.archive{
            let exports = unsafe { row_slice(self.exports, row.export_start, row.export_count) };
            let mut index = 0;
            archive.exports.retain(|_| {
                let keep = exports[index].keep != 0;
                index += 1;
                keep
            });
        }
        object
    }
}
unsafe extern "C" fn extract<Payload: ReadSection>(
    context: *mut c_void, library: u64, name: Bytes,
) -> AppendStatus {
    let context = unsafe { &mut *context.cast::<Context<'_, Payload>>() };
    let result = context.libraries[library as usize].extract(text(&name), context.stack_output);
    context.append_result(result)
}
unsafe extern "C" fn native_archive<Payload>(context: *mut c_void, index: u64) -> u64 {
    let context = unsafe { &mut *context.cast::<Context<'_, Payload>>() };
    let result = Library::native(context.sources[index as usize].archive().unwrap().bytes.clone());
    match result {
        Ok(library) => {
            context.libraries.push(library);
            context.libraries.len() as u64
        }
        Err(error) => {
            context.error = Some(error);
            0
        }
    }
}
unsafe extern "C" fn binding<Payload: ReadSection>(
    context: *mut c_void, view: &View, request: ResourceRequest,
) -> AppendStatus {
    let context=unsafe{&mut *context.cast::<Context<'_, Payload>>()};
    let runtime=unsafe{std::slice::from_raw_parts(request.runtime,request.runtime_count as usize)};
    let locals = if request.local_count == 0 {
        &[]
    } else {
        unsafe { std::slice::from_raw_parts(request.locals, request.local_count as usize) }
    };
    // B activates archives from live sections. Borrow those sources in their original order.
    let result = resource_object(
        context.sources.len(),
        |index| (unsafe { (*view.objects.add(index)).active_archive != 0 }).then(|| context.sources[index].archive().unwrap()),
        request.types, request.programs, runtime, locals,
    ).map(|code| code.map(Payload::from_generated));
    context.append_result(result)
}
pub(super) fn entry<'a, Payload: ReadSection>(
    inputs: Inputs<'a, Payload>, stack_output: bool, borrowed: impl Fn(&'a Vec<u8>) -> Payload,
) -> Result<Selection<Payload>> {
    select(inputs, Roots::Entry { stack_output }, borrowed)
}
pub(super) fn select<'a, Payload: ReadSection>(
    inputs: Inputs<'a, Payload>, roots: Roots<'_>,
    borrowed: impl Fn(&'a Vec<u8>) -> Payload,
) -> Result<Selection<Payload>> {
    let (native_mode, types, programs, roots, root_count, stack_output) = match roots {
        Roots::Entry { stack_output } => (0, 0, 0, std::ptr::null(), 0, stack_output),
        Roots::Symbols(roots, types, programs) => (1, u64::from(types), u64::from(programs), roots.rows, roots.count, false),
    };
    let mut context = Context { sources: inputs.sources, libraries: inputs.libraries, stack_output, error: None };
    let input = SelectionInput {
        objects: context.sources.len() as u64,
        libraries: context.libraries.len() as u64,
        runtime: if native_mode != 0 { crate::resource::MODULE_RUNTIME_SYMBOLS.len() as u64 } else { 0 },
    };
    let params = Params { native_mode, types, programs, roots, root_count, runtime_library: Bytes::new(crate::resource::RUNTIME_LIBRARY) };
    let host = SelectionHost {
        object: object_view::<Payload>, rows: object_rows::<Payload>, runtime: runtime_name,
        extract: extract::<Payload>, archive: native_archive::<Payload>, resources: binding::<Payload>,
    };
    let product = unsafe { choose(input, params, std::ptr::from_mut(&mut context).cast(), host) };
    let result = &product.result;
    match result.error{
        0=>{},
        1=>return Err("原生链接需要且只能有一个实际应用或算法库入口对象".into()),
        2=>return Err(format!("重复定义模块符号 {}",text(&result.name)).into()),
        3=>return Err(format!("未定义模块符号 {}",text(&result.name)).into()),
        4=>return Err(format!("模块接口不匹配 {}；调用方与定义须使用相同的类型、布局、访问及函数事实",text(&result.name)).into()),
        5=>return Err(format!("静态库目录选中的模块 {} 未定义请求符号 {}",text(&result.owner),text(&result.name)).into()),
        6=>return Err(format!("模块资源缺少所属CPU入口 {}",text(&result.name)).into()),
        7=>return Err(context.error.take().unwrap()),
        8=>return Err(format!("模块 {} 的实际引用缺少导入合同 {}",text(&result.owner),text(&result.name)).into()),
        9=>return Err("无法为链接选择分配内存".into()),
        code=>return Err(format!("原生链接选择失败 {code}").into()),
    }
    if native_mode == 0 {
        context.sources.swap(0, result.entry as usize);
    }
    let write_coff = !stack_output && matches!(result.plan.product, EntryProduct::HostApplication | EntryProduct::Dll);
    let rows = unsafe { row_slice(product.view.objects, 0, product.view.object_count) };
    let objects = context.sources.into_iter().zip(rows).filter_map(|(source, &row)| {
        (row.selected != 0).then(|| product.view.materialize(source, row, &borrowed, write_coff, &result.slots))
    }).collect();
    Ok(Selection { objects, plan: result.plan })
}
