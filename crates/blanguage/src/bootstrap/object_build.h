module bootstrap.object_build;
import blink.windows.native_rows;
import bootstrap.bindings;
import bootstrap.object_store;
import bootstrap.object_emit;
import bootstrap.resource_factory;

struct EmittedLayoutInfo {
    u32 kind; // 0=None, 1=Function, 2=Startup, 3=Print, 4=ImportThunk
    u32 scalar;
    u64 source_index;
};

struct ObjectBuildIdentity {
    u32 kind; // 0=Application, 1=Library, 2=Module
    u32 reserved;
    BindingBytes name;
    BindingBytes interface;
    BindingBytes prefix;
    BindingBytes header;
    BindingBytes binding;
    address requirements;
    u64 requirement_count;
};

struct ObjectBuildExtra {
    address code_lens;       // *const u64 (function_count)
    address unwind_ptrs;     // *const address (function_count)
    address unwind_lens;     // *const u64 (function_count)
    address export_names;    // *const BindingBytes (export_count, Module only)
    address export_contracts;// *const BindingBytes (export_count, Module only)
    u64 export_count;
    address import_contracts;// *const BindingBytes (emit_input.import_count)
    u32 add_defined_symbols; // 1 for Library (adds all defined functions as symbols)
    u32 reserved;
};

struct EmittedObjectBuild {
    address object;
    EmitObjectStatus status;
    u32 stack_bytes;
    BindingBytes missing_function;
    address factory_entries; // *const FactoryRelocation (owned by object's arena)
    u64 factory_entry_count;
    address section_layouts; // *const EmittedLayoutInfo (owned by object's arena)
    u64 section_count;
};

extern "C" EmittedObjectBuild object_build_emitted(
    EmitObjectInput emit_input,
    ObjectBuildIdentity identity,
    ObjectBuildExtra extra
) on cpu;

extern "C" void object_build_emit_factory(
    address obj,
    FactoryInfo info,
    BindingBytes image,
    address entries,
    u64 entry_count,
    BindingBytes abi
) on cpu;
