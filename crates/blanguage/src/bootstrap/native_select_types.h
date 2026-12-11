module bootstrap.native_select_types;
import bootstrap.bindings;

const u64 OBJECT_BYTES=216u64;
const u64 SECTION_BYTES=104u64;
const u64 RELOCATION_BYTES=80u64;
const u64 SYMBOL_BYTES=72u64;
const u64 IMPORT_BYTES=32u64;
const u64 EXPORT_BYTES=24u64;
const u64 FRAME_BYTES=48u64;
const u64 LOCAL_BYTES=32u64;

struct SelectObject {
    u64 kind;BindingBytes name;u64 section_start;u64 section_count;u64 symbol_start;u64 symbol_count;
    u64 import_start;u64 import_count;u64 export_start;u64 export_count;u64 code_start;u64 code_count;
    u64 frame_start;u64 frame_count;BindingBytes prefix;u64 archive;u64 has_resources;u64 selected;u64 active_archive;u64 keep_archive;u64 borrowed;u64 stack_bytes;
    u64 relocation_start;u64 relocation_count;u64 source;
};
struct SelectSection {
    u64 owner;u64 flags;address associated;u64 associated_count;u64 relocation_start;u64 relocation_count;u64 live;u64 mapping;
    BindingBytes name;address body;u64 length;u64 zero_fill;
};
struct SelectRelocation {u64 kind;u64 section;BindingBytes name;BindingBytes dll;u64 rewrite;u64 offset;u64 coff_kind;u64 value;};
struct SelectSymbol {BindingBytes name;BindingBytes contract;u64 owner;u64 section;u64 keep;u64 value;u64 function;};
struct SelectImport {BindingBytes name;BindingBytes contract;};
struct SelectExport {BindingBytes name;u64 keep;};
struct SelectFrame {u64 section;u64 present;u64 keep;u64 mapping;u64 start;address original;};
struct SelectLocal {BindingBytes slot;BindingBytes name;};
struct SelectRuntime {BindingBytes name;u64 used;};
struct SelectView {
    address objects;u64 object_count;address sections;u64 section_count;address relocations;
    address symbols;u64 symbol_count;address imports;address exports;address code;address frames;
    address runtime;u64 runtime_count;u64 library_count;
};
struct SelectSourceEntry {address handle;u32 borrowed;u32 reserved;u64 rust_index;};
enum SelectAppend:u32 { Unchanged=0; Appended=1; Failed=2; };
struct SelectExtracted {address handle;SelectAppend status;u32 reserved;};
struct SelectResource {address runtime;u64 runtime_count;address locals;u64 local_count;u64 types;u64 programs;};
enum EntryProduct:u32 { None=0; Pe=1; HostApplication=2; Dll=3; DllWithoutArchive=4; };
struct EntryPlan {EntryProduct product;u32 uses_runtime;u64 stack_reserve;};
struct SelectSlots {address rows;u64 count;};
struct SelectResult {
    u64 error;BindingBytes name;BindingBytes owner;u64 entry;EntryPlan plan;SelectSlots slots;u64 resource_error;
};
struct SelectProduct {
    SelectResult result;SelectView view;address resource_object;u64 resource_index;
};