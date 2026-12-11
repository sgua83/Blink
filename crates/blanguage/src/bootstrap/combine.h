module bootstrap.combine;
import bootstrap.native_select_types;
import bootstrap.coff_write;
struct CombineObject {
    u64 section_start;u64 section_count;u64 symbol_start;u64 symbol_count;
    u64 frame_start;u64 frame_count;
};
struct CombineSection {
    // A null source with nonzero byte_length denotes zero fill when writing.
    address name;u64 name_length;address bytes;u64 byte_length;u64 flags;u64 object;
    u64 group;u64 begin;u64 padding;u64 relocation_start;u64 relocation_base;
};
struct CombineGroup {u64 first;u64 size;u64 relocation_count;u64 file_required;};
struct CombineSymbol {address name;u64 name_length;u64 section;u64 value;};
struct CombineName {address name;u64 length;};
struct CombineRelocation {
    u64 source;u64 slot;u64 offset;u64 target_kind;u64 section;u64 value;address name;u64 name_length;
    u64 kind;address library;u64 library_length;
};
struct CombineFrame {u64 section;u64 start;u64 present;u64 relocation_start;address original;};
struct CombinePlan {u64 groups;u64 imports;u64 absolutes;u64 error;u64 at;};
struct CombineSource {
    address objects; u64 object_count;
    address sections; u64 section_count;
    address symbols; u64 symbol_count;
    address relocations; u64 relocation_count;
    address frames; u64 frame_count;
};
struct CombineWorkspace {
    address storage; address sections; u64 section_count; address groups;
    address symbols; u64 symbol_count; address relocations; u64 relocation_count;
    address frames; u64 frame_count; address order; CombinePlan plan;
};

extern "C" CombineWorkspace prepare(CombineSource source,address local,u64 local_count,u32 pe) on cpu;
extern "C" void release(address storage) on cpu;
CombineSection section_at(address sections,u64 i) on cpu;
CombineGroup group_at(address groups,u64 i) on cpu;
void encode_section(CombineSection row,address output) on cpu;
struct CombineIssue { u64 error; CombineName name; };
CombineIssue combine_issue(CombineWorkspace workspace) on cpu;

struct CombinedModuleSection {
    CombineName name;
    u64 byte_offset;
    u64 byte_length;
    u64 relocation_count;
    u64 flags;
};
struct CombinedModule {
    CombineIssue issue;
    address storage;
    address pool;
    address sections;
    u64 section_count;
    address bytes;
    address symbols;
    u64 symbol_count;
    address relocations;
    u64 relocation_count;
};
extern "C" CombinedModule module_image(CombineSource source,address local,u64 local_count) on cpu;
extern "C" void release_module_image(address storage,address pool) on cpu;

struct LinkProjection {address storage;CombineSource source;};

extern "C" u64 retain_selection(address product) on cpu;
extern "C" LinkProjection project_selection(read SelectProduct product) on cpu;
extern "C" LinkProjection project_selection_handle(address product,inout u32 failed) on cpu;
extern "C" CoffEncoded encode_selected_coff(read SelectView view,u64 index,address imports) on cpu;
