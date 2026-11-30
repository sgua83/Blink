//! B owns layout and rebasing for both reports and native outputs.
//! Native output writes the selected COFF bytes directly into its own sections.
use super::{Result, Selected};
use crate::{
    names::ModuleName,
    native::{CoffRelocationStatus, ModuleCode, ModuleRelocation, ModuleSection, ModuleTarget},
    object::{Definition, LinkSectionBytes, Relocation, Section, SectionData, Target, stack::{self, Call, CallTarget}},
};
use std::{collections::BTreeMap, ffi::c_void};

#[repr(C)]
pub(super) struct CombineSection {
    name:*const u8,name_length:u64,bytes:*const u8,byte_length:u64,flags:u64,object:u64,
    group:u64,begin:u64,padding:u64,relocation_start:u64,relocation_base:u64,
}
#[repr(C)]
pub(super) struct CombineGroup { first:usize, size:usize, relocation_count:usize, file_required:u64 }
#[repr(C)]
struct CombineSymbol {name:*const u8,name_length:u64,section:u64,value:u64}
#[repr(C)]
pub(super) struct CombineRelocation {
    source:u64,slot:u64,offset:u64,target_kind:u64,section:u64,value:u64,
    name:*const u8,name_length:u64,kind:u64,library:*const u8,library_length:u64,
}
#[repr(C)]
struct CombineFrame {section:u64,start:u64,present:u64,relocation_start:usize}
#[repr(C)]
struct CombinePlan {
    groups: usize,
    imports: usize,
    absolutes: usize,
    error: u64,
    at: usize,
}

#[repr(C)]
struct CombineSourceObject {
    sections: *const c_void,
    section_count: usize,
    symbols: *const c_void,
    symbol_count: usize,
    frames: *const c_void,
    frame_count: usize,
}

#[repr(C)]
struct CombineSourceSection {
    name: *const u8,
    name_length: usize,
    bytes: *const u8,
    byte_length: usize,
    flags: u64,
    relocations: *const c_void,
    relocation_count: usize,
}

#[repr(C)]
struct CombineSource {
    context: *const c_void,
    count: usize,
    object: unsafe extern "C" fn(*const c_void, usize) -> CombineSourceObject,
    relocation_count: unsafe extern "C" fn(*const c_void, usize) -> usize,
    section: unsafe extern "C" fn(*const c_void, *const c_void, usize) -> CombineSourceSection,
    symbol: unsafe extern "C" fn(*const c_void, usize) -> CombineSymbol,
    relocation: unsafe extern "C" fn(*const c_void, usize) -> CombineRelocation,
    frame: unsafe extern "C" fn(*const c_void, usize) -> CombineFrame,
}

#[repr(C)]
struct CombineWorkspace {
    storage: *mut c_void,
    rows: *const CombineSection,
    row_count: usize,
    groups: *const CombineGroup,
    symbols: *const CombineSymbol,
    symbol_count: usize,
    relocations: *mut CombineRelocation,
    relocation_count: usize,
    frames: *const CombineFrame,
    frame_count: usize,
    order: *mut c_void,
    plan: CombinePlan,
}

unsafe extern "C" {
    #[link_name = "bootstrap.combine::prepare"]
    fn combine_prepare(source: CombineSource, local: *const ModuleName<'_>, local_count: usize, pe: u32) -> CombineWorkspace;
    #[link_name = "bootstrap.combine::release"]
    fn combine_release(storage: *mut c_void);
    #[link_name = "bootstrap.combine::encode"]
    fn combine_encode(workspace: &CombineWorkspace, context: *mut c_void,
        destination: unsafe extern "C" fn(*mut c_void, usize) -> *mut u8);
}

impl Drop for CombineWorkspace {
    fn drop(&mut self) {
        unsafe { combine_release(self.storage) }
    }
}

unsafe extern "C" fn module_destination(context: *mut c_void, group: usize) -> *mut u8 {
    unsafe { (*context.cast::<ModuleSection>().add(group)).bytes.as_mut_ptr() }
}

pub(super) fn module(
    mut objects: Vec<Selected<LinkSectionBytes<'_>>>, local: &[ModuleName<'_>],
) -> Result<ModuleCode> {
    let workspace = prepare(&objects, local, extent, false)?;
    let rows = unsafe { std::slice::from_raw_parts(workspace.rows, workspace.row_count) };
    let groups = unsafe { std::slice::from_raw_parts(workspace.groups, workspace.plan.groups) };
    let symbols = unsafe { std::slice::from_raw_parts(workspace.symbols, workspace.symbol_count) };
    let relocations = unsafe { std::slice::from_raw_parts(workspace.relocations, workspace.relocation_count) };
    let mut sections: Vec<_> = groups.iter().map(|group| {
        let first = &rows[group.first];
        // The first selected section still owns the original UTF-8 name.
        let name = unsafe {
            std::str::from_utf8_unchecked(std::slice::from_raw_parts(first.name, first.name_length as usize))
        };
        ModuleSection {
            name: name.to_owned(), bytes: Vec::with_capacity(group.size), flags: first.flags as u32,
            relocations: Vec::with_capacity(group.relocation_count),
        }
    }).collect();
    unsafe { combine_encode(&workspace, sections.as_mut_ptr().cast(), module_destination); }
    for (section, group) in sections.iter_mut().zip(groups) {
        // The writer initialized the byte extent, including any alignment gaps.
        unsafe { section.bytes.set_len(group.size); }
    }

    // B rebased the unique definitions and relocations in their original rows.
    let mut defined = BTreeMap::new();
    let definitions = objects.iter_mut().flat_map(|object| std::mem::take(&mut object.definitions));
    for (definition, symbol) in definitions.zip(symbols) {
        defined.insert(definition.name, (usize::try_from(symbol.section)?, u32::try_from(symbol.value)?));
    }
    let selected_sections = objects.into_iter().flat_map(|object| object.sections);
    let mut relocations = relocations.iter();
    for (section, row) in selected_sections.zip(rows) {
        let output = &mut sections[usize::try_from(row.group)?].relocations;
        for mut relocation in section.relocations {
            let row = relocations.next().unwrap();
            relocation.offset = usize::try_from(row.offset)?;
            if row.target_kind == 0 {
                relocation.target = Target::Section(usize::try_from(row.section)?, u32::try_from(row.value)?);
            }
            output.push(relocation.into());
        }
    }
    Ok(ModuleCode { sections, symbols: defined })
}

#[repr(C)]
struct PeLinkSource {
    rows: *const CombineSection,
    row_count: usize,
    groups: *const CombineGroup,
    group_count: usize,
    relocations: *mut CombineRelocation,
    relocation_count: usize,
    import_count: usize,
    absolute_count: usize,
    stack_reserve: u64,
}

#[repr(C)]
struct PeOutput {
    context: *mut std::ffi::c_void,
    reserve: unsafe extern "C" fn(*mut std::ffi::c_void, usize) -> *mut u8,
}

#[repr(C)]
struct PeWriteResult {
    error: u64,
    status: CoffRelocationStatus,
    kind: u32,
    length: usize,
}

unsafe extern "C" {
    #[link_name = "bootstrap.pe::link"]
    fn write_pe(source: PeLinkSource, output: PeOutput) -> PeWriteResult;
}

unsafe extern "C" fn reserve_pe(context: *mut std::ffi::c_void, bytes: usize) -> *mut u8 {
    let output = unsafe { &mut *context.cast::<Vec<u8>>() };
    match output.try_reserve_exact(bytes) {
        Ok(()) => output.as_mut_ptr(),
        Err(_) => std::ptr::null_mut(),
    }
}

pub(super) fn link_pe(objects: Vec<Selected<LinkSectionBytes<'_>>>, stack_reserve: u64) -> Result<Vec<u8>> {
    let workspace = prepare(&objects, &[], extent, true)?;
    let source = PeLinkSource {
        rows: workspace.rows, row_count: workspace.row_count,
        groups: workspace.groups, group_count: workspace.plan.groups,
        relocations: workspace.relocations, relocation_count: workspace.relocation_count,
        import_count: workspace.plan.imports, absolute_count: workspace.plan.absolutes, stack_reserve,
    };
    let mut output = Vec::new();
    // The synchronous writer borrows the final capacity and initializes the file on success.
    let destination = PeOutput { context: std::ptr::from_mut(&mut output).cast(), reserve: reserve_pe };
    let written = unsafe { write_pe(source, destination) };
    match written.error {
        0 => {}
        1 => return Err("PE映像或节目录超出格式范围".into()),
        2 => return Err("重定位引用未知节".into()),
        3 => return Err("无法分配PE链接工作区或输出缓冲".into()),
        4 => return Err("应用目标文件缺少展开信息".into()),
        code => return Err(format!("PE格式生成失败 {code}").into()),
    }
    written.status.result(written.kind)?;
    unsafe { output.set_len(written.length); }
    Ok(output)
}

pub(super) fn report(
    mut objects: Vec<Selected<usize>>, budget: Option<u64>, reserve: Option<u64>, runtime: bool,
) -> Result<String> {
    let workspace = prepare(&objects, &[], |&length| (std::ptr::null(), length), false)?;
    let relocations = unsafe { std::slice::from_raw_parts(workspace.relocations, workspace.relocation_count) };
    let frames = unsafe { std::slice::from_raw_parts(workspace.frames, workspace.frame_count) };
    let source_frames = objects.iter_mut().flat_map(|object| std::mem::take(&mut object.stack));
    let frames = source_frames.zip(frames).map(|(mut frame, row)| {
        if let Some(position) = &mut frame.coff {
            *position = (usize::try_from(row.section)?, u32::try_from(row.start)?);
            for call in &mut frame.calls {
                if let Call::Reference { relocation, .. } = call {
                    *relocation += row.relocation_start;
                }
            }
        }
        Ok(frame)
    }).collect::<Result<Vec<_>>>()?;
    let code = stack::Code {
        target: &|_, slot| {
            let row = &relocations[slot];
            if row.target_kind == 0 {
                CallTarget::Section(row.section as usize, row.value as u32)
            } else {
                // Imported names borrow from the selected objects through report rendering.
                let name = unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(row.name, row.name_length as usize)) };
                let dll = unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(row.library, row.library_length as usize)) };
                CallTarget::Import { dll, name }
            }
        },
        frames: &frames,
        definitions: stack::Definitions::Linked(&[]),
    };
    Ok(stack::report(&objects[0].name, code, budget, reserve, runtime))
}

fn extent(bytes: &LinkSectionBytes<'_>) -> (*const u8, usize) {
    let bytes = bytes.as_ref();
    (bytes.as_ptr(), bytes.len())
}

struct CombineBorrow<'a, Payload> {
    objects: &'a [Selected<Payload>],
    extent: fn(&Payload) -> (*const u8, usize),
}

// These views borrow original selected records. B owns indexing, projection order and storage.
unsafe extern "C" fn source_object<Payload>(context: *const c_void, index: usize) -> CombineSourceObject {
    let source = unsafe { &*context.cast::<CombineBorrow<'_, Payload>>() };
    let object = &source.objects[index];
    CombineSourceObject {
        sections: object.sections.as_ptr().cast(), section_count: object.sections.len(),
        symbols: object.definitions.as_ptr().cast(), symbol_count: object.definitions.len(),
        frames: object.stack.as_ptr().cast(), frame_count: object.stack.len(),
    }
}

unsafe extern "C" fn relocation_count<Payload>(sections: *const c_void, index: usize) -> usize {
    let entry = unsafe { &*sections.cast::<Section<SectionData<Payload>>>().add(index) };
    entry.relocations.len()
}

unsafe extern "C" fn source_section<Payload>(
    context: *const c_void, sections: *const c_void, index: usize,
) -> CombineSourceSection {
    let source = unsafe { &*context.cast::<CombineBorrow<'_, Payload>>() };
    let entry = unsafe { &*sections.cast::<Section<SectionData<Payload>>>().add(index) };
    let (bytes, byte_length) = match &entry.bytes {
        SectionData::Initialized(bytes) => (source.extent)(bytes),
        SectionData::ZeroFill(length) => (std::ptr::null(), *length),
    };
    CombineSourceSection {
        name: entry.name.as_ptr(), name_length: entry.name.len(),
        bytes, byte_length, flags: u64::from(entry.flags),
        relocations: entry.relocations.as_ptr().cast(), relocation_count: entry.relocations.len(),
    }
}

unsafe extern "C" fn source_symbol(symbols: *const c_void, index: usize) -> CombineSymbol {
    let symbol = unsafe { &*symbols.cast::<Definition>().add(index) };
    CombineSymbol {
        name: symbol.name.as_ptr(), name_length: symbol.name.len() as u64,
        section: symbol.section as u64, value: u64::from(symbol.value),
    }
}

unsafe extern "C" fn source_relocation(rows: *const c_void, index: usize) -> CombineRelocation {
    let row = unsafe { &*rows.cast::<Relocation>().add(index) };
    let empty = "";
    let (target_kind, section, value, name, library) = match &row.target {
        Target::Section(section, value) => (0, *section as u64, u64::from(*value), empty, empty),
        Target::Import(import) => (1, 0, 0, import.name.as_str(), import.dll.as_str()),
        Target::Symbol(name) => (2, 0, 0, name.as_str(), empty),
    };
    CombineRelocation {
        source: 0, slot: 0, offset: row.offset as u64,
        target_kind, section, value, name: name.as_ptr(), name_length: name.len() as u64,
        kind: u64::from(row.kind), library: library.as_ptr(), library_length: library.len() as u64,
    }
}

unsafe extern "C" fn source_frame(frames: *const c_void, index: usize) -> CombineFrame {
    let frame = unsafe { &*frames.cast::<stack::Frame>().add(index) };
    let (section, start, present) = frame.coff.map_or((0, 0, 0), |(section, start)| (section as u64, u64::from(start), 1));
    CombineFrame { section, start, present, relocation_start: 0 }
}

fn prepare<Payload>(
    objects: &[Selected<Payload>], local: &[ModuleName<'_>],
    extent: fn(&Payload) -> (*const u8, usize), pe: bool,
) -> Result<CombineWorkspace> {
    let input = CombineBorrow { objects, extent };
    let source = CombineSource {
        context: std::ptr::from_ref(&input).cast(), count: objects.len(),
        object: source_object::<Payload>, relocation_count: relocation_count::<Payload>,
        section: source_section::<Payload>, symbol: source_symbol, relocation: source_relocation, frame: source_frame,
    };
    let workspace = unsafe { combine_prepare(source, local.as_ptr(), local.len(), u32::from(pe)) };
    match workspace.plan.error {
        0 => Ok(workspace),
        1 => Err("合并节偏移超出32位范围".into()),
        2 => Err("模块符号地址溢出".into()),
        3 => Err("栈函数节地址溢出".into()),
        4 => Err("模块节地址溢出".into()),
        5 => {
            let row = unsafe { &*workspace.relocations.add(workspace.plan.at) };
            let name = unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(row.name, row.name_length as usize)) };
            Err(format!("未定义模块符号 {name}").into())
        }
        6 => {
            let symbol = unsafe { &*workspace.symbols.add(workspace.plan.at) };
            let name = unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(symbol.name, symbol.name_length as usize)) };
            Err(format!("重复定义模块符号 {name}").into())
        }
        7 => Err("无法分配COFF节组合工作区".into()),
        code => Err(format!("COFF节组合失败 {code}").into()),
    }
}

impl From<Relocation> for ModuleRelocation {
    fn from(Relocation { offset, kind, target }: Relocation) -> Self {
        let target = match target {
            Target::Section(section, value) => ModuleTarget::Section { section, value },
            Target::Import(import) => ModuleTarget::Import(crate::ast::ExternalName {
                library: import.dll, symbol: import.name,
            }),
            Target::Symbol(_) => unreachable!(),
        };
        Self { offset, kind, target }
    }
}
