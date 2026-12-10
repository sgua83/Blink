//! 编译完成的 Windows x64 COFF 目标文件；机器码、重定位及运行库依赖在编译阶段确定。
mod coff;
pub(crate) use coff::{CoffEncoded, CoffError, NativeImports};
pub(crate) mod stack {
    pub(crate) use super::coff::stack_report::{report, report_selected};
}
pub(crate) use coff::Reader as ObjectReader;
pub(crate) use coff::ReadBuild as CoffBuildInputs;
#[cfg(feature = "compiler")]
pub(crate) use coff::facts::Layout as CodeLayout;
// This name is stored in compiled objects. The linker resolves it through the installed runtime package.
pub(crate) const RUNTIME_LINK_INPUT: &str = "BRuntime";
use crate::file_bytes::FileBytes;
use std::{collections::BTreeMap, ffi::c_void, ops::{Deref, Range}, path::Path, ptr::{self, NonNull}, slice, sync::Arc};
pub(crate) type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;

#[derive(Clone, Copy)]
pub(crate) enum ReadMode {
    Full,
    Link { stack: bool },
}

#[derive(Clone, Copy)]
#[repr(C)]
pub(crate) struct BindingBytes {
    pub(crate) bytes: *const u8,
    pub(crate) length: usize,
}

impl BindingBytes {
    pub(crate) const EMPTY: Self = Self { bytes: ptr::null(), length: 0 };
    pub(crate) fn from_slice(bytes: &[u8]) -> Self { Self { bytes: bytes.as_ptr(), length: bytes.len() } }
    pub(crate) fn from_str(text: &str) -> Self { Self::from_slice(text.as_bytes()) }
    pub(crate) unsafe fn as_bytes<'a>(self) -> &'a [u8] {
        if self.length == 0 { &[] } else { unsafe { slice::from_raw_parts(self.bytes, self.length) } }
    }
    pub(crate) unsafe fn as_str<'a>(self) -> &'a str {
        unsafe { std::str::from_utf8_unchecked(self.as_bytes()) }
    }
}

#[derive(Clone, Copy)]
#[repr(C)]
pub(crate) struct ObjSymbol {
    pub(crate) name: BindingBytes,
    pub(crate) contract: BindingBytes,
    pub(crate) section: u64,
    pub(crate) value: u32,
    pub(crate) function: u32,
}

#[derive(Clone, Copy)]
#[repr(C)]
pub(crate) struct ObjImport {
    pub(crate) name: BindingBytes,
    pub(crate) contract: BindingBytes,
}

#[derive(Clone, Copy)]
#[repr(C)]
pub(crate) struct ObjRequirement {
    pub(crate) name: BindingBytes,
    pub(crate) kind: u64,
}

#[derive(Clone, Copy)]
#[repr(C)]
pub(crate) struct ObjHeaderView {
    pub(crate) kind: u32, // 0 = Application, 1 = Library, 2 = Module
    pub(crate) stack_bytes: u32,
    pub(crate) name: BindingBytes,
    pub(crate) interface: BindingBytes,
    pub(crate) prefix: BindingBytes,
    pub(crate) header: BindingBytes,
    pub(crate) binding: BindingBytes,
    pub(crate) requirements: *const ObjRequirement,
    pub(crate) requirement_count: u64,
    pub(crate) symbols: *const ObjSymbol,
    pub(crate) symbol_count: u64,
    pub(crate) imports: *const ObjImport,
    pub(crate) import_count: u64,
    pub(crate) section_count: u64,
    pub(crate) has_archive: u32,
    pub(crate) has_resource: u32,
    pub(crate) archive_bytes: BindingBytes,
    pub(crate) libraries: *const BindingBytes,
    pub(crate) library_count: u64,
    pub(crate) exports: *const BindingBytes,
    pub(crate) export_count: u64,
    pub(crate) res_prefix: BindingBytes,
    pub(crate) res_types: u32,
    pub(crate) res_programs: u32,
    pub(crate) res_abi: BindingBytes,
    pub(crate) has_code_section: u32,
    pub(crate) reserved: u32,
}

unsafe extern "C" {
    #[link_name = "bootstrap.object_store::object_store_destroy"]
    fn object_store_destroy(obj: *mut c_void);
    #[link_name = "bootstrap.object_store::object_store_header"]
    fn object_store_header(obj: *mut c_void) -> ObjHeaderView;
    #[link_name = "bootstrap.object_store::object_store_expand_runtime_libs"]
    fn object_store_expand_runtime_libs(
        obj: *mut c_void, marker: BindingBytes, runtime_libs: *const BindingBytes, runtime_count: u64,
    ) -> u32;
    #[cfg(feature = "compiler")]
    #[link_name = "bootstrap.object_store::object_store_set_archive"]
    fn object_store_set_archive(
        obj: *mut c_void, bytes: BindingBytes, copy_flag: u32,
        libraries: *const BindingBytes, library_count: u64,
        exports: *const BindingBytes, export_count: u64,
    );
}

#[cfg(feature = "compiler")]
pub(crate) struct PreparedArchive {
    pub(crate) bytes: ObjectBytes,
    pub(crate) libraries: Vec<String>,
    pub(crate) exports: Vec<String>,
}

#[cfg(feature = "compiler")]
#[repr(C)]
pub(crate) struct EntryArchive {
    bytes: *mut u8,
    length: usize,
    error: ArchiveError,
}

#[cfg(feature = "compiler")]
impl EntryArchive {
    pub(crate) fn finish(self, exports: Vec<String>, runtime: bool) -> Result<PreparedArchive> {
        // The B archive writer transfers the initialized process-heap buffer.
        let bytes = unsafe { crate::file_bytes::FileBytes::from_heap(self.bytes, self.length) };
        self.error.check()?;
        let libraries = if runtime { vec![RUNTIME_LINK_INPUT.into()] } else { Vec::new() };
        Ok(PreparedArchive { bytes: ObjectBytes::captured(bytes), libraries, exports })
    }
}

/// Execution participation carried by a compiled module's public interface.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, PartialOrd, Ord)]
#[repr(u32)]
pub(crate) enum Requirement {
    #[default]
    Invocation,
    Domain,
    Host,
}

#[derive(Clone)]
pub(crate) enum Kind {
    Module {
        interface: Arc<str>,
        requirements: Arc<BTreeMap<String, Requirement>>,
        stack_bytes: u32,
    },
    Application {
        stack_bytes: u32,
    },
    Library {
        prefix: String,
        header: String,
        binding: String,
    },
}

/// B-owned compiled object container. All sections, relocations, symbols, imports,
/// stack frames, and archive/resource metadata live inside `bootstrap.object_store::ObjectStore`.
pub struct Object {
    handle: NonNull<c_void>,
    backing: Option<ObjectBytes>,
    #[cfg(feature = "compiler")]
    layouts: Vec<Option<CodeLayout>>,
}

// B stores only owned heap/arena memory and immutable slices backed by `backing`.
// Exclusive mutation requires `&mut Self`.
unsafe impl Send for Object {}
unsafe impl Sync for Object {}

impl Drop for Object {
    fn drop(&mut self) {
        unsafe { object_store_destroy(self.handle.as_ptr()); }
    }
}

impl Object {
    pub(crate) unsafe fn from_handle(handle: NonNull<c_void>, backing: Option<ObjectBytes>) -> Self {
        Self {
            handle,
            backing,
            #[cfg(feature = "compiler")]
            layouts: Vec::new(),
        }
    }

    pub(crate) fn handle(&self) -> *mut c_void { self.handle.as_ptr() }

    pub(crate) fn header(&self) -> ObjHeaderView {
        unsafe { object_store_header(self.handle.as_ptr()) }
    }

    pub fn name(&self) -> &str {
        unsafe { self.header().name.as_str() }
    }

    pub(crate) fn is_module(&self) -> bool { self.header().kind == 2 }

    pub(crate) fn module_interface(&self) -> Option<&str> {
        let hdr = self.header();
        (hdr.kind == 2).then(|| unsafe { hdr.interface.as_str() })
    }

    pub(crate) fn module_requirements(&self) -> BTreeMap<String, Requirement> {
        let hdr = self.header();
        let mut out = BTreeMap::new();
        if hdr.requirement_count == 0 { return out; }
        let rows = unsafe { slice::from_raw_parts(hdr.requirements, hdr.requirement_count as usize) };
        for row in rows {
            let kind = match row.kind {
                0 => Requirement::Invocation,
                1 => Requirement::Domain,
                _ => Requirement::Host,
            };
            out.insert(unsafe { row.name.as_str() }.to_owned(), kind);
        }
        out
    }

    pub(crate) fn library_bindings(&self) -> (&str, &str, &str) {
        let hdr = self.header();
        if hdr.kind == 1 {
            unsafe { (hdr.header.as_str(), hdr.binding.as_str(), hdr.prefix.as_str()) }
        } else {
            ("", "", "")
        }
    }

    pub(crate) fn symbols(&self) -> &[ObjSymbol] {
        let hdr = self.header();
        if hdr.symbol_count == 0 { &[] } else { unsafe { slice::from_raw_parts(hdr.symbols, hdr.symbol_count as usize) } }
    }

    pub(crate) fn imports(&self) -> &[ObjImport] {
        let hdr = self.header();
        if hdr.import_count == 0 { &[] } else { unsafe { slice::from_raw_parts(hdr.imports, hdr.import_count as usize) } }
    }

    pub(crate) fn import_names(&self) -> impl Iterator<Item = &str> + '_ {
        self.imports().iter().map(|imp| unsafe { imp.name.as_str() })
    }

    pub(crate) fn archive_libraries(&self) -> &[BindingBytes] {
        let hdr = self.header();
        if hdr.has_archive == 0 || hdr.library_count == 0 {
            &[]
        } else {
            unsafe { slice::from_raw_parts(hdr.libraries, hdr.library_count as usize) }
        }
    }

    pub(crate) fn archive_bytes(&self) -> Option<ObjectBytes> {
        let hdr = self.header();
        if hdr.has_archive == 0 { return None; }
        let backing = self.backing.as_ref()?;
        if hdr.archive_bytes.length == 0 {
            return Some(backing.slice(0..0));
        }
        let start = hdr.archive_bytes.bytes.addr() - backing.as_ptr().addr();
        Some(backing.slice(start..start + hdr.archive_bytes.length))
    }

    pub(crate) fn has_runtime_library(&self, marker: &str) -> bool {
        self.archive_libraries().iter().any(|lib| unsafe { lib.as_str() } == marker)
    }

    pub(crate) fn expand_runtime_libs(&mut self, marker: &str, runtime_libs: &[String]) -> bool {
        let rows: Vec<BindingBytes> = runtime_libs.iter().map(|s| BindingBytes::from_str(s)).collect();
        unsafe {
            object_store_expand_runtime_libs(
                self.handle.as_ptr(), BindingBytes::from_str(marker), rows.as_ptr(), rows.len() as u64,
            ) != 0
        }
    }

    #[cfg(feature = "compiler")]
    pub(crate) fn set_archive(&mut self, archive: PreparedArchive) {
        let libs: Vec<BindingBytes> = archive.libraries.iter().map(|s| BindingBytes::from_str(s)).collect();
        let exps: Vec<BindingBytes> = archive.exports.iter().map(|s| BindingBytes::from_str(s)).collect();
        let bytes = BindingBytes::from_slice(&archive.bytes);
        unsafe {
            object_store_set_archive(
                self.handle.as_ptr(), bytes, 0, libs.as_ptr(), libs.len() as u64, exps.as_ptr(), exps.len() as u64,
            );
        }
        self.backing = Some(archive.bytes);
    }

    #[cfg(feature = "compiler")]
    pub(crate) fn has_code_section(&self) -> bool { self.header().has_code_section != 0 }

    #[cfg(feature = "compiler")]
    pub(crate) fn layout(&self, index: usize) -> Option<&CodeLayout> {
        self.layouts.get(index).and_then(Option::as_ref)
    }

    #[cfg(feature = "compiler")]
    pub(crate) fn set_factory_code_layout(&mut self, code_section: usize) {
        let total = self.header().section_count as usize;
        if self.layouts.len() < total {
            self.layouts.resize_with(total, || None);
        }
        if code_section < self.layouts.len() {
            self.layouts[code_section] = Some(CodeLayout::ResourceFactory);
        }
    }

    pub fn stack_report(&self, budget: Option<u64>) -> String {
        stack::report(self, budget, crate::resource::RUNTIME_LIBRARY)
    }
    pub fn write(&self, path: &Path) -> Result<()> {
        if let Some(parent) = path.parent() {
            crate::file_bytes::create_dir_all(parent)?;
        }
        crate::file_bytes::write(path, &self.coff_bytes()?)?;
        Ok(())
    }
    pub(crate) fn coff_bytes(&self) -> Result<Vec<u8>> {
        coff::encode(self)
    }
    pub fn read(path: &Path) -> Result<Self> {
        coff::decode(&ObjectBytes::read(path)?, ReadMode::Full)
    }
    pub(crate) fn build_bytes(&self, inputs: &[u8]) -> Result<Vec<u8>> {
        coff::encode_build(self, Some(inputs))
    }
}

#[cfg(feature = "compiler")]
pub use coff::facts::{CodeSelection, code_facts, code_facts_with_observations, source_facts};

#[cfg(feature = "compiler")]
impl Object {
    /// Captures original generated code ranges as independent material, without compiling code.
    /// This request borrows the original payloads through the physical COFF binding plan.
    /// Executable object metadata and the attached runtime archive are outside this capture.
    /// Capture returns an error if a code section lacks its original producer layout.
    pub fn code_observations(&self) -> Result<Vec<u8>> {
        coff::facts::capture(self)
    }
}

#[cfg(feature = "compiler")]
pub(crate) use emission::{BuildIdentity, BuiltObject, build_emitted};

#[cfg(feature = "compiler")]
mod emission {
    use super::*;
    use crate::{ir::Scalar, native::{NativeCode, NativeSymbol}};

    pub(crate) enum BuildIdentity<'a> {
        Application,
        Module {
            interface: &'a str,
            requirements: &'a BTreeMap<String, Requirement>,
            exports: &'a crate::module::ContractTable,
        },
        Library {
            prefix: &'a str,
            header: &'a str,
            binding: &'a str,
        },
    }

    pub(crate) struct BuiltObject {
        pub(crate) object: Object,
        pub(crate) factory_entries: *const c_void,
        pub(crate) factory_entry_count: u64,
    }

    #[repr(u32)]
    enum NativeTargetKind { Print = 0, External = 1, Function = 2 }

    #[repr(C)]
    struct EmittedInputRelocation {
        offset: usize,
        kind: NativeTargetKind,
        scalar: u32,
        first: BindingBytes,
        second: BindingBytes,
    }

    #[repr(C)]
    struct EmittedInputCall {
        offset: usize,
        direct: u32,
        reserved: u32,
    }

    #[repr(C)]
    struct EmittedFunctionInput {
        name: BindingBytes,
        code: *mut u8,
        function_end: u64,
        stack_bytes: u32,
        entry: u32,
        reloc_start: usize,
        reloc_count: usize,
        call_start: usize,
        call_count: usize,
    }

    #[repr(C)]
    struct EmitObjectInput {
        functions: *const EmittedFunctionInput,
        function_count: usize,
        factory_count: usize,
        application: u32,
        reserved: u32,
        relocations: *const EmittedInputRelocation,
        calls: *const EmittedInputCall,
        imports: *const BindingBytes,
        import_count: usize,
        prefix: BindingBytes,
        runtime: BindingBytes,
    }

    #[repr(u32)]
    #[expect(dead_code, reason = "B emitter produces these statuses")]
    enum EmitObjectStatus { Ready = 0, FunctionEndOverflow = 1, MissingFunction = 2 }

    #[repr(C)]
    struct ObjectBuildIdentity {
        kind: u32,
        reserved: u32,
        name: BindingBytes,
        interface: BindingBytes,
        prefix: BindingBytes,
        header: BindingBytes,
        binding: BindingBytes,
        requirements: *const ObjRequirement,
        requirement_count: u64,
    }

    #[repr(C)]
    struct ObjectBuildExtra {
        code_lens: *const u64,
        unwind_ptrs: *const *const u8,
        unwind_lens: *const u64,
        export_names: *const BindingBytes,
        export_contracts: *const BindingBytes,
        export_count: u64,
        import_contracts: *const BindingBytes,
        add_defined_symbols: u32,
        reserved: u32,
    }

    #[repr(C)]
    struct EmittedLayoutInfo {
        kind: u32,
        scalar: u32,
        source_index: u64,
    }

    #[repr(C)]
    struct EmittedObjectBuild {
        object: *mut c_void,
        status: EmitObjectStatus,
        stack_bytes: u32,
        missing_function: BindingBytes,
        factory_entries: *const c_void,
        factory_entry_count: u64,
        section_layouts: *const EmittedLayoutInfo,
        section_count: u64,
    }

    unsafe extern "C" {
        #[link_name = "bootstrap.object_build::object_build_emitted"]
        fn object_build_emitted(
            emit_input: EmitObjectInput,
            identity: ObjectBuildIdentity,
            extra: ObjectBuildExtra,
        ) -> EmittedObjectBuild;
    }

    fn scalar_from_code(code: u32) -> Scalar {
        match code {
            0 => Scalar::F32, 1 => Scalar::U32, 2 => Scalar::I32, 3 => Scalar::Bool,
            4 => Scalar::U64, 5 => Scalar::I64, 6 => Scalar::F64,
            7 => Scalar::U8, 8 => Scalar::I8, 9 => Scalar::U16, _ => Scalar::I16,
        }
    }

    pub(crate) fn build_emitted(
        name: &str,
        identity: BuildIdentity<'_>,
        native: Option<(String, NativeCode)>,
        defined: Vec<(String, NativeCode)>,
        factory_entry_count: usize,
        imports: &BTreeMap<String, Vec<u8>>,
        prefix: &str,
    ) -> Result<BuiltObject> {
        let application = u32::from(native.is_some());
        let mut all = Vec::with_capacity(usize::from(native.is_some()) + defined.len());
        if let Some(entry) = native { all.push(entry); }
        all.extend(defined);

        let mut input_funcs = Vec::with_capacity(all.len());
        let mut code_lens = Vec::with_capacity(all.len());
        let mut unwind_ptrs = Vec::with_capacity(all.len());
        let mut unwind_lens = Vec::with_capacity(all.len());
        let mut input_relocs = Vec::new();
        let mut input_calls = Vec::new();
        for (func_index, (fname, code)) in all.iter_mut().enumerate() {
            let reloc_start = input_relocs.len();
            for rel in &code.relocations {
                let (kind, scalar, first, second) = match &rel.target {
                    NativeSymbol::Print(s) => (NativeTargetKind::Print, *s as u32, BindingBytes::EMPTY, BindingBytes::EMPTY),
                    NativeSymbol::External(ext) => (
                        NativeTargetKind::External, 0,
                        BindingBytes::from_str(&ext.library), BindingBytes::from_str(&ext.symbol),
                    ),
                    NativeSymbol::Function(target) => (
                        NativeTargetKind::Function, 0, BindingBytes::from_str(target), BindingBytes::EMPTY,
                    ),
                };
                input_relocs.push(EmittedInputRelocation { offset: rel.offset, kind, scalar, first, second });
            }
            let call_start = input_calls.len();
            for call in &code.calls {
                let (offset, direct) = match *call { Some(offset) => (offset, 1), None => (0, 0) };
                input_calls.push(EmittedInputCall { offset, direct, reserved: 0 });
            }
            code_lens.push(code.bytes.len() as u64);
            unwind_ptrs.push(code.unwind.as_ptr());
            unwind_lens.push(code.unwind.len() as u64);
            input_funcs.push(EmittedFunctionInput {
                name: BindingBytes::from_str(fname),
                code: code.bytes.as_mut_ptr(),
                function_end: code.function_end as u64,
                stack_bytes: code.stack_bytes,
                entry: u32::from(application != 0 && func_index == 0),
                reloc_start,
                reloc_count: code.relocations.len(),
                call_start,
                call_count: code.calls.len(),
            });
        }
        let import_names: Vec<BindingBytes> = imports.keys().map(|s| BindingBytes::from_str(s)).collect();
        let import_contracts: Vec<BindingBytes> = imports.values().map(|v| BindingBytes::from_slice(v)).collect();

        let mut req_rows = Vec::new();
        let mut export_names = Vec::new();
        let mut export_contracts = Vec::new();
        let (kind_code, interface, lib_prefix, lib_header, lib_binding, add_defined_symbols) = match identity {
            BuildIdentity::Application => (0, "", "", "", "", 0),
            BuildIdentity::Library { prefix, header, binding } => (1, "", prefix, header, binding, 1),
            BuildIdentity::Module { interface, requirements, exports } => {
                for (rname, rkind) in requirements {
                    req_rows.push(ObjRequirement { name: BindingBytes::from_str(rname), kind: *rkind as u64 });
                }
                for (ename, contract) in exports.iter() {
                    export_names.push(BindingBytes::from_str(ename));
                    export_contracts.push(BindingBytes::from_slice(contract.get().unwrap()));
                }
                (2, interface, "", "", "", 0)
            }
        };

        let emit_input = EmitObjectInput {
            functions: input_funcs.as_ptr(),
            function_count: input_funcs.len(),
            factory_count: factory_entry_count,
            application,
            reserved: 0,
            relocations: input_relocs.as_ptr(),
            calls: input_calls.as_ptr(),
            imports: import_names.as_ptr(),
            import_count: import_names.len(),
            prefix: BindingBytes::from_str(prefix),
            runtime: BindingBytes::from_str(crate::resource::RUNTIME_LIBRARY),
        };
        let build_id = ObjectBuildIdentity {
            kind: kind_code,
            reserved: 0,
            name: BindingBytes::from_str(name),
            interface: BindingBytes::from_str(interface),
            prefix: BindingBytes::from_str(lib_prefix),
            header: BindingBytes::from_str(lib_header),
            binding: BindingBytes::from_str(lib_binding),
            requirements: req_rows.as_ptr(),
            requirement_count: req_rows.len() as u64,
        };
        let extra = ObjectBuildExtra {
            code_lens: code_lens.as_ptr(),
            unwind_ptrs: unwind_ptrs.as_ptr(),
            unwind_lens: unwind_lens.as_ptr(),
            export_names: export_names.as_ptr(),
            export_contracts: export_contracts.as_ptr(),
            export_count: export_names.len() as u64,
            import_contracts: import_contracts.as_ptr(),
            add_defined_symbols,
            reserved: 0,
        };

        let built = unsafe { object_build_emitted(emit_input, build_id, extra) };
        match built.status {
            EmitObjectStatus::Ready => {}
            EmitObjectStatus::FunctionEndOverflow => return Err(u32::try_from(u64::MAX).unwrap_err().into()),
            EmitObjectStatus::MissingFunction => {
                let text = unsafe { built.missing_function.as_str() };
                return Err(format!("缺少模块函数接口 {text}").into());
            }
        }
        let handle = NonNull::new(built.object).expect("B object_build_emitted returned null");
        let mut object = unsafe { Object::from_handle(handle, None) };
        let layout_rows = if built.section_count == 0 {
            &[]
        } else {
            unsafe { slice::from_raw_parts(built.section_layouts, built.section_count as usize) }
        };
        object.layouts = layout_rows.iter().map(|info| match info.kind {
            1 => {
                let code = &mut all[info.source_index as usize].1;
                code.tail_regions.take().map(|tails| CodeLayout::Function {
                    tails,
                    references: std::mem::take(&mut code.tail_references),
                    sources: std::mem::replace(&mut code.sources, crate::native::CodeSources::Unavailable),
                })
            }
            2 => Some(CodeLayout::Startup),
            3 => Some(CodeLayout::Print(scalar_from_code(info.scalar))),
            4 => Some(CodeLayout::ImportThunk),
            _ => None,
        }).collect();
        Ok(BuiltObject {
            object,
            factory_entries: built.factory_entries,
            factory_entry_count: built.factory_entry_count,
        })
    }
}

fn has_signature(bytes: &[u8]) -> bool {
    unsafe { archive_has_signature(bytes.as_ptr(), bytes.len()) }
}

pub enum Input {
    Object(Object),
    Library(Library),
}
impl Input {
    pub fn read(path: &Path) -> Result<Self> {
        ObjectBytes::read(path)?.decode_input(ReadMode::Full, Self::Object, Self::Library)
    }
    /// 编译导入已有模块接口；不重编库成员。
    pub fn objects(self) -> Result<Vec<Object>> {
        match self {
            Self::Object(object) => Ok(vec![object]),
            Self::Library(library) => (0..library.member_count())
                .filter_map(|index| {
                    let member=library.member(index);
                    (member.available!=0).then(|| {
                        let (name,bytes)=library.member_bytes(member.member);
                        member_object(name, &bytes, library.native, ReadMode::Full)
                    })
                }).collect(),
        }
    }
}
/// The compiled declarations and contracts consumed by source compilation.
pub struct CompiledInterface {
    pub(crate) name: String,
    pub(crate) kind: Kind,
    pub(crate) definitions: BTreeMap<String, Vec<u8>>,
}

impl CompiledInterface {
    /// Reads source-facing interfaces in the original COFF input order.
    pub fn read(path: &Path) -> Result<Vec<Self>> {
        let bytes = FileBytes::read_path(path)?;
        if !has_signature(&bytes) {
            return Ok(vec![read_interface(&bytes)?]);
        }
        let members = list_archive_members(&bytes)?;
        let mut interfaces = Vec::with_capacity(members.as_slice().len());
        for member in members.as_slice() {
            interfaces.push(read_member_interface(
                member.name.validated_name(&bytes), member.body.bytes(&bytes),
            )?);
        }
        Ok(interfaces)
    }
}

fn read_interface(bytes: &[u8]) -> Result<CompiledInterface> {
    let (name, kind, definitions) = coff::Reader::new(bytes)?.interface()?;
    Ok(CompiledInterface { name, kind, definitions })
}

fn read_member_interface(name: &str, bytes: &[u8]) -> Result<CompiledInterface> {
    read_interface(bytes).map_err(|error| format!("静态库成员 {name}：{error}").into())
}

#[derive(Clone)]
enum Storage {
    Captured(Arc<FileBytes>),
}

// The original snapshot owns storage. Each consumer holds the range it reads.
#[derive(Clone)]
pub(crate) struct ObjectBytes {
    storage: Storage,
    range: Range<usize>,
}

impl ObjectBytes {
    pub(crate) fn read(path: &Path) -> Result<Self> {
        Ok(Self::captured(FileBytes::read_path(path)?))
    }

    pub(crate) fn read_optional(path: &Path) -> std::io::Result<Option<Self>> {
        FileBytes::read_optional_path(path).map(|bytes| bytes.map(Self::captured))
    }

    pub(crate) fn captured(bytes: FileBytes) -> Self {
        let range = 0..bytes.len();
        Self { storage: Storage::Captured(Arc::new(bytes)), range }
    }

    pub(crate) fn decode_input<Output>(
        self,
        mode: ReadMode,
        object: impl FnOnce(Object) -> Output,
        library: impl FnOnce(Library) -> Output,
    ) -> Result<Output> {
        if has_signature(&self) {
            Ok(library(Library::decode(self, false)?))
        } else {
            Ok(object(coff::decode(&self, mode)?))
        }
    }

    pub(super) fn slice(&self, range: Range<usize>) -> Self {
        let start = self.range.start;
        Self { storage: self.storage.clone(), range: start + range.start..start + range.end }
    }
}

impl Deref for ObjectBytes {
    type Target = [u8];

    fn deref(&self) -> &[u8] {
        let Storage::Captured(bytes) = &self.storage;
        &bytes[self.range.clone()]
    }
}

impl AsRef<[u8]> for ObjectBytes {
    fn as_ref(&self) -> &[u8] { self }
}

fn member_object(name: &str, bytes: &ObjectBytes, native: bool, mode: ReadMode) -> Result<Object> {
    (if native { coff::Reader::new(bytes)?.native(name) } else { coff::decode(bytes, mode) })
        .map_err(|error| format!("静态库成员 {name}：{error}").into())
}
pub struct Library {
    directory: NonNull<std::ffi::c_void>,
    bytes: ObjectBytes,
    native: bool,
}
impl Library {
    pub(crate) fn interfaces(&self) -> impl Iterator<Item = Result<CompiledInterface>> + '_ {
        (0..self.member_count()).filter_map(move |index| {
            let member = self.member(index);
            (member.available != 0).then(|| {
                let member = member.member;
                read_member_interface(member.name.validated_name(&self.bytes), member.body.bytes(&self.bytes))
            })
        })
    }
}

// The compiler moves this unique directory into its native worker. B keeps
// only CRT allocations and immutable input ranges; mutation requires &mut Self.
unsafe impl Send for Library {}
impl Drop for Library {
    fn drop(&mut self) { unsafe {library_destroy(self.directory.as_ptr());} }
}
#[repr(C)]
#[derive(Clone, Copy)]
struct ArchiveRange { start: usize, length: usize }
impl ArchiveRange {
    fn range(self) -> Range<usize> { self.start..self.start + self.length }
    fn bytes<'a>(&self, bytes: &'a [u8]) -> &'a [u8] { &bytes[self.range()] }
    fn validated_name<'a>(&self, bytes: &'a [u8]) -> &'a str {
        // B hands off this name only after the UTF-8 receiver accepts it.
        unsafe { std::str::from_utf8_unchecked(self.bytes(bytes)) }
    }
}
#[repr(C)]
#[derive(Clone, Copy)]
struct ArchiveReadMember { name: ArchiveRange, body: ArchiveRange }
#[repr(u32)]
#[derive(Clone, Copy)]
enum ArchiveReadError {
    None, Truncated, Header, Decimal, MissingDirectory, ZeroIndex,
    IndexRange, StringOffset, UnterminatedString, UnterminatedName, MemberOffset, Receiver, Allocation, Signature,
}
#[repr(C)]
#[derive(Clone, Copy)]
struct ArchiveReadResult { error: ArchiveReadError, at: usize, invalid_name: ArchiveRange }
#[repr(C)]
struct ArchiveMemberList { members: *mut ArchiveReadMember, count: usize, read: ArchiveReadResult }
impl ArchiveMemberList {
    fn as_slice(&self) -> &[ArchiveReadMember] {
        if self.count == 0 { &[] } else { unsafe { std::slice::from_raw_parts(self.members, self.count) } }
    }
}
impl Drop for ArchiveMemberList {
    fn drop(&mut self) { unsafe { release_member_list(self.members); } }
}
#[repr(C)]
struct ArchiveLoad {
    library: *mut std::ffi::c_void,
    read: ArchiveReadResult,
}
unsafe extern "C" {
    #[link_name = "bootstrap.archive::has_signature"]
    fn archive_has_signature(bytes: *const u8, length: usize) -> bool;
    #[link_name = "bootstrap.archive::load"]
    fn archive_load(bytes: *const u8, length: usize, recognized: bool) -> ArchiveLoad;
    #[link_name = "bootstrap.archive::list_members"]
    fn archive_list_members(bytes: *const u8, length: usize) -> ArchiveMemberList;
    #[link_name = "bootstrap.archive::release_member_list"]
    fn release_member_list(members: *mut ArchiveReadMember);
    #[link_name="bootstrap.archive::library_member_count"]
    fn library_member_count(library:*mut std::ffi::c_void)->usize;
    #[link_name="bootstrap.archive::library_member"]
    fn library_member(library:*mut std::ffi::c_void,index:usize)->ArchiveMemberState;
    #[link_name="bootstrap.archive::library_take"]
    fn library_take(library:*mut std::ffi::c_void,name:*const u8,length:usize)->ArchiveSelection;
    #[link_name="bootstrap.archive::library_destroy"]
    fn library_destroy(library:*mut std::ffi::c_void);
}
#[repr(C)]
struct ArchiveMemberState {member:ArchiveReadMember,available:u32}
#[repr(C)]
struct ArchiveSelection {member:ArchiveReadMember,result:u32}

fn archive_read_result(bytes: &[u8], result: ArchiveReadResult) -> Result<()> {
    if matches!(result.error, ArchiveReadError::Receiver) && result.invalid_name.length > 0 {
        return Err(std::str::from_utf8(result.invalid_name.bytes(bytes)).unwrap_err().into());
    }
    let message=match result.error {
        ArchiveReadError::None => return Ok(()),
        ArchiveReadError::Truncated => "静态库被截断",
        ArchiveReadError::Header => "静态库成员头错误",
        ArchiveReadError::Decimal => "静态库十进制成员大小或名称偏移错误",
        ArchiveReadError::MissingDirectory => "COFF 静态库缺少第二链接成员",
        ArchiveReadError::ZeroIndex => "静态库成员索引为零",
        ArchiveReadError::IndexRange => "静态库成员索引越界",
        ArchiveReadError::StringOffset => "静态库字符串偏移错误",
        ArchiveReadError::UnterminatedString => "静态库字符串未终止",
        ArchiveReadError::UnterminatedName => "静态库成员名未终止",
        ArchiveReadError::MemberOffset => "静态库成员偏移超出 COFF 格式",
        ArchiveReadError::Receiver => "静态库输出接收失败",
        ArchiveReadError::Signature => "COFF 静态库签名错误",
        ArchiveReadError::Allocation => return Err("静态库目录内存分配失败".into()),
    };
    Err(format!("{message}（归档字节偏移 {}）",result.at).into())
}
impl Library {
    pub(crate) fn native(bytes:ObjectBytes)->Result<Self> {
        Self::decode(bytes, true)
    }
    fn decode(bytes: ObjectBytes, native: bool) -> Result<Self> {
        // File input passed archive classification. The embedded range arrives from its COFF section.
        let recognized = !native;
        let result = unsafe { archive_load(bytes.as_ptr(), bytes.len(), recognized) };
        archive_read_result(&bytes, result.read)?;
        // Successful load transfers the directory while the original bytes stay owned here.
        let directory = unsafe { NonNull::new_unchecked(result.library) };
        Ok(Self { directory, bytes, native })
    }
    fn member_count(&self)->usize {unsafe{library_member_count(self.directory.as_ptr())}}
    fn member(&self,index:usize)->ArchiveMemberState {unsafe{library_member(self.directory.as_ptr(),index)}}
    fn member_bytes(&self,member:ArchiveReadMember)->(&str,ObjectBytes) {
        (member.name.validated_name(&self.bytes),self.bytes.slice(member.body.range()))
    }
    pub(crate) fn extract(&mut self, symbol: &str, stack_output: bool) -> Result<Option<Object>> {
        let selected=unsafe{library_take(self.directory.as_ptr(),symbol.as_ptr(),symbol.len())};
        match selected.result {
            0=>return Ok(None),
            1=>{},
            _=>return Err("静态库目录未指向对象成员".into()),
        }
        let (name,bytes)=self.member_bytes(selected.member);
        let object=member_object(name, &bytes, self.native, ReadMode::Link { stack: stack_output })?;
        if !object.is_module() {
            return Err(format!("静态库成员 {name} 不是独立模块").into());
        }
        Ok(Some(object))
    }
}
#[repr(u32)]
pub(super) enum ArchiveError {
    None, MemberField, MemberOffset, SymbolCount, MemberCount, MemberIndex, Allocation, Source,
}
impl ArchiveError {
    pub(super) fn check(self) -> Result<()> {
        match self {
            ArchiveError::None => Ok(()),
            ArchiveError::MemberField => Err("静态库成员头字段超出 COFF 格式".into()),
            ArchiveError::MemberOffset => Err("静态库成员偏移超出 COFF u32 范围".into()),
            ArchiveError::SymbolCount => Err("静态库符号数量超出 COFF u32 范围".into()),
            ArchiveError::MemberCount => Err("静态库成员数量超出 COFF u32 范围".into()),
            ArchiveError::MemberIndex => Err("静态库符号的成员编号超出 COFF u16 范围".into()),
            ArchiveError::Allocation => Err("静态库写出内存分配失败".into()),
            ArchiveError::Source => Err("静态库成员生成失败".into()),
        }
    }
}

fn list_archive_members(source: &[u8]) -> Result<ArchiveMemberList> {
    let list = unsafe { archive_list_members(source.as_ptr(), source.len()) };
    archive_read_result(source, list.read)?;
    Ok(list)
}

/// 将已编译模块保存为标准 COFF 静态库；原对象字节保持。
pub fn archive(inputs: &[impl AsRef<Path>], path: &Path) -> Result<()> {
    coff::file_archive(inputs, path, false)
}

/// Publish the compiled modules and native import members for static host linking.
pub fn host_archive(inputs: &[impl AsRef<Path>], path: &Path) -> Result<()> {
    coff::file_archive(inputs, path, true)
}
