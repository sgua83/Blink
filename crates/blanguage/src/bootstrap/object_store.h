module bootstrap.object_store;
import blink.windows.native_rows;
import bootstrap.bindings;
import bootstrap.coff_format;
import bootstrap.metadata;
import bootstrap.native_resources;

// Owned flat records inside a B-managed CompiledObject.
struct ObjSection {
    BindingBytes name;
    address body;
    u64 length;
    u32 flags;
    u32 zero_fill;
    u64 reloc_start;
    u64 reloc_count;
    u64 assoc_start;
    u64 assoc_count;
};

struct ObjReloc {
    u64 offset;
    u16 kind;
    u16 target_kind; // 0 = Section, 1 = Symbol, 2 = Import
    u32 value;
    u64 section;
    BindingBytes name;
    BindingBytes dll;
};

struct ObjSymbol {
    BindingBytes name;
    BindingBytes contract;
    u64 section;
    u32 value;
    u32 function;
};

struct ObjImport {
    BindingBytes name;
    BindingBytes contract;
};

struct ObjFrame {
    BindingBytes name;
    u32 has_coff;
    u32 local;
    u64 section;
    u32 start;
    u32 reserved;
    u64 call_start;
    u64 call_count;
    address owner;
};

struct ObjCall {
    u32 kind; // 0 = Reference, 1 = Tail, 2 = Indirect, 3 = Unreported
    u32 reserved;
    u64 relocation;
    BindingBytes reason;
};

struct ObjSectionLayout {
    u32 kind; // 0 = Missing, 1 = Function, 2 = Startup, 3 = Print, 4 = ImportThunk, 5 = ResourceFactory
    u32 scalar;
    address code;
};

struct ObjLayouts {
    address rows;
    u64 count;
};

struct ObjectStore {
    address arena;
    u32 kind;
    u32 stack_bytes;
    BindingBytes name;
    BindingBytes interface;
    BindingBytes prefix;
    BindingBytes header;
    BindingBytes binding;
    Rows requirements; // MetadataRequirement
    Rows sections;     // ObjSection
    Rows relocations;  // ObjReloc
    Rows associated;   // u64
    Rows symbols;      // ObjSymbol
    Rows imports;      // ObjImport
    u32 has_archive;
    u32 has_resource;
    BindingBytes archive_bytes;
    Rows libraries;    // BindingBytes
    Rows exports;      // BindingBytes
    BindingBytes res_prefix;
    u32 res_types;
    u32 res_programs;
    BindingBytes res_abi;
    Rows res_codes;    // BindingBytes
    Rows frames;       // ObjFrame
    Rows calls;        // ObjCall
    Rows layouts;      // ObjSectionLayout
};

struct ObjHeaderView {
    u32 kind; // 0 = Application, 1 = Library, 2 = Module
    u32 stack_bytes;
    BindingBytes name;
    BindingBytes interface;
    BindingBytes prefix;
    BindingBytes header;
    BindingBytes binding;
    address requirements;
    u64 requirement_count;
    address symbols;
    u64 symbol_count;
    address imports;
    u64 import_count;
    u64 section_count;
    u32 has_archive;
    u32 has_resource;
    BindingBytes archive_bytes;
    address libraries;
    u64 library_count;
    address exports;
    u64 export_count;
    BindingBytes res_prefix;
    u32 res_types;
    u32 res_programs;
    BindingBytes res_abi;
    u32 has_code_section;
    u32 reserved;
};

// Helpers shared by object_coff / object_link / object_build
address obj_row_ptr(address base, u64 index, u64 stride) on cpu;
address obj_must_alloc_bytes(u64 bytes) on cpu;
address obj_must_alloc_zeroed(u64 bytes) on cpu;
address obj_push_row(inout Rows rows, u64 stride) on cpu requires nonzero(stride);
void obj_ensure_rows(inout Rows rows, u64 needed, u64 stride) on cpu requires nonzero(stride);
address object_store_alloc_bytes(address obj, u64 length) on cpu;
address object_store_alloc_zeroed(address obj, u64 length) on cpu;
BindingBytes object_store_copy(address obj, BindingBytes src) on cpu;
extern "C" BindingRelocation read_obj_relocation(address records, u64 index) on cpu;

// Lifecycle & mutation
extern "C" address object_store_create() on cpu;
extern "C" void object_store_destroy(address obj) on cpu;

extern "C" void object_store_set_identity(
    address obj, u32 kind, BindingBytes name, u32 stack_bytes,
    BindingBytes interface, BindingBytes prefix, BindingBytes header, BindingBytes binding,
    address requirements, u64 requirement_count
) on cpu;

extern "C" u64 object_store_add_section(
    address obj, BindingBytes name, address body, u64 length, u32 flags, u32 zero_fill, u32 copy_body,
    address relocs, u64 reloc_count, address assocs, u64 assoc_count
) on cpu;

extern "C" void object_store_add_symbol(
    address obj, BindingBytes name, u64 section, u32 value, u32 function, BindingBytes contract
) on cpu;

extern "C" void object_store_add_import(address obj, BindingBytes name, BindingBytes contract) on cpu;

extern "C" void object_store_set_archive(
    address obj, BindingBytes bytes, u32 copy_flag,
    address libraries, u64 library_count,
    address exports, u64 export_count
) on cpu;

extern "C" void object_store_attach_entry_archive(
    address obj, BindingBytes bytes, u32 runtime,
    address packed_exports, u64 packed_length, u64 export_count
) on cpu;
extern "C" void release_entry_archive_exports(address packed_exports) on cpu;

extern "C" void object_store_set_resource(
    address obj, BindingBytes prefix, u32 types, u32 programs,
    BindingBytes abi, address codes, u64 code_count
) on cpu;

extern "C" void object_store_add_frame(
    address obj, BindingBytes name, u32 has_coff, u64 section, u32 start, u32 local,
    address calls, u64 call_count
) on cpu;
extern "C" void object_store_set_layouts(address obj, address layouts, u64 count) on cpu;
extern "C" void object_store_set_factory_layout(address obj, u64 code_section) on cpu;
extern "C" ObjLayouts object_store_layouts(address obj) on cpu;

// Inspection & runtime library splice
extern "C" ObjHeaderView object_store_header(address obj) on cpu;
extern "C" u32 object_store_expand_runtime_libs(
    address obj, BindingBytes marker, address runtime_libs, u64 runtime_count
) on cpu;
extern "C" ResourceRow object_store_resource_row(address obj) on cpu;
