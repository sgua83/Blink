//! 链接期资源基址和工厂地址。B 交付静态数据、定义和标准重定位。
use super::Result;
use crate::object::{Archive, Definition, Kind, Object, Relocation, Section, Symbol, Target};

#[derive(Clone, Copy)]
#[repr(C)]
pub(super) struct ImportBytes {
    pub(super) bytes: *const u8,
    pub(super) length: u64,
}

impl ImportBytes {
    pub(super) fn new(text: &str) -> Self { Self::borrow(text.as_bytes()) }

    fn borrow(bytes: &[u8]) -> Self {
        Self { bytes: bytes.as_ptr(), length: bytes.len() as u64 }
    }

    unsafe fn text(&self) -> &str {
        if self.length == 0 { return ""; }
        // The B producer borrows UTF-8 names through the synchronous handoff.
        unsafe { std::str::from_utf8_unchecked(std::slice::from_raw_parts(self.bytes, self.length as usize)) }
    }
}

#[repr(C)]
struct ResourceModule { prefix: ImportBytes, abi: ImportBytes, types: u64, programs: u64 }

#[derive(Clone, Copy)]
#[repr(C)]
pub(super) struct ResourceLocal { pub(super) slot: ImportBytes, pub(super) name: ImportBytes }

#[repr(C)]
pub(super) struct ResourceRuntime { pub(super) name: ImportBytes, pub(super) used: u64 }

#[repr(C)]
struct ResourceInput {
    modules: *const ResourceModule,
    module_count: usize,
    locals: *const ResourceLocal,
    local_count: usize,
    runtime: *const ResourceRuntime,
    runtime_count: usize,
    root_abi: ImportBytes,
    runtime_library: ImportBytes,
    has_root_abi: u64,
    types: u64,
    programs: u64,
}

#[repr(C)]
struct ResourceStatus { error: u64, at: usize }

#[repr(C)]
struct ResourceName { prefix: ImportBytes, suffix: ImportBytes }

impl ResourceName {
    unsafe fn owned(&self) -> String {
        let prefix = unsafe { self.prefix.text() };
        let suffix = unsafe { self.suffix.text() };
        let mut name = String::with_capacity(prefix.len() + suffix.len());
        name.push_str(prefix);
        name.push_str(suffix);
        name
    }
}

#[repr(C)]
struct ResourceHost {
    context: *mut Generated,
    section: unsafe extern "C" fn(*mut Generated, ImportBytes, usize, u32) -> *mut u8,
    definition: unsafe extern "C" fn(*mut Generated, ResourceName, usize, u32, u32),
    relocation: unsafe extern "C" fn(*mut Generated, ResourceName, ImportBytes, usize, usize, u16),
}

unsafe extern "C" {
    #[link_name = "bootstrap.native_resources::generate"]
    fn generate(input: ResourceInput, host: ResourceHost) -> ResourceStatus;
}

unsafe extern "C" fn section(context: *mut Generated, name: ImportBytes, size: usize, flags: u32) -> *mut u8 {
    let sections = &mut unsafe { &mut *context }.sections;
    let mut bytes = vec![0; size];
    let output = bytes.as_mut_ptr();
    sections.push(Section {
        name: unsafe { name.text() }.to_owned(), bytes, flags,
        associated: Vec::new(), layout: None, relocations: Vec::new(),
    });
    output
}

unsafe extern "C" fn definition(
    context: *mut Generated, name: ResourceName, section: usize, value: u32, function: u32,
) {
    unsafe { &mut *context }.definitions.push(Definition {
        name: unsafe { name.owned() }, section, value, function: function != 0,
    });
}

unsafe extern "C" fn relocation(
    context: *mut Generated, name: ResourceName, library: ImportBytes, section: usize, offset: usize, kind: u16,
) {
    let name = unsafe { name.owned() };
    let target = if library.length == 0 {
        Target::Symbol(name)
    } else {
        Target::Import(crate::object::Import { dll: unsafe { library.text() }.to_owned(), name })
    };
    unsafe { &mut *context }.sections[section].relocations.push(Relocation { offset, kind, target });
}

pub(super) struct Generated {
    pub sections: Vec<Section>,
    pub definitions: Vec<Definition>,
}

impl Generated {
    pub const NAME: &str = "@blink.resources@";

    pub fn into_object(self) -> Object {
        let imports = self.sections.iter().flat_map(|section| &section.relocations)
            .filter_map(|relocation| match &relocation.target {
                Target::Symbol(name) => Some((name.clone(), Vec::new())),
                _ => None,
            }).collect();
        let symbols = self.definitions.into_iter().map(|definition| Symbol {
            definition, contract: Vec::new(),
        }).collect();
        Object {
            name: Self::NAME.into(),
            kind: Kind::Module { interface: "".into(), requirements: Default::default(), stack_bytes: 0 },
            sections: self.sections.into_iter().map(Section::initialized).collect(),
            symbols,
            imports,
            archive: None,
            stack: Vec::new(),
        }
    }
}

pub(super) fn resources<'archive>(
    archives: impl IntoIterator<Item = &'archive Archive>,
    types: u32,
    programs: u32,
    runtime: &[ResourceRuntime],
    locals: &[ResourceLocal],
    root_abi: Option<&[u8]>,
) -> Result<Option<Generated>> {
    let modules: Vec<_> = archives.into_iter().filter_map(|archive| archive.resources.as_ref())
        .map(|row| ResourceModule {
            prefix: ImportBytes::new(&row.prefix),
            abi: ImportBytes::borrow(&row.abi),
            types: row.types.into(),
            programs: row.programs.into(),
        }).collect();
    if modules.is_empty() { return Ok(None); }
    let input = ResourceInput {
        modules: modules.as_ptr(), module_count: modules.len(),
        locals: locals.as_ptr(), local_count: locals.len(),
        runtime: runtime.as_ptr(), runtime_count: runtime.len(),
        root_abi: ImportBytes::borrow(root_abi.unwrap_or_default()),
        runtime_library: ImportBytes::new(crate::resource::RUNTIME_LIBRARY),
        has_root_abi: u64::from(root_abi.is_some()),
        types: types.into(), programs: programs.into(),
    };
    let mut output = Generated { sections: Vec::new(), definitions: Vec::new() };
    let host = ResourceHost { context: &mut output, section, definition, relocation };
    let status = unsafe { generate(input, host) };
    match status.error {
        0 => Ok(Some(output)),
        1 => Err("模块资源 C ABI 不一致，须重编为同一实际资源 ABI".into()),
        2 => {
            let prefix = unsafe { modules[status.at].prefix.text() };
            Err(format!("重复的模块资源定义 {prefix}").into())
        }
        3 => Err("模块类型索引超出原生 ABI".into()),
        4 => Err("模块程序索引超出原生 ABI".into()),
        5 => Err("模块资源字段位置超出COFF格式".into()),
        code => Err(format!("模块资源绑定失败 {code}").into()),
    }
}
