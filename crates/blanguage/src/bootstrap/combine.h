module bootstrap.combine;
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
struct CombineSourceObject {
    address sections; u64 section_count;
    address symbols; u64 symbol_count;
    address frames; u64 frame_count;
};
struct CombineSourceSection {
    address name; u64 name_length; address bytes; u64 byte_length; u64 flags;
    address relocations; u64 relocation_count;
};
struct CombineSource {
    address context; u64 count;
    cfn<CombineSourceObject,address,u64> object;
    cfn<u64,address,u64> relocation_count;
    cfn<CombineSourceSection,address,address,u64> section;
    cfn<CombineSymbol,address,u64> symbol;
    cfn<CombineRelocation,address,u64> relocation;
    cfn<CombineFrame,address,u64> frame;
};
struct CombineWorkspace {
    address storage; address sections; u64 section_count; address groups;
    address symbols; u64 symbol_count; address relocations; u64 relocation_count;
    address frames; u64 frame_count; address order; CombinePlan plan;
};

extern "C" CombineWorkspace prepare(CombineSource source,address local,u64 local_count,u32 pe) on cpu
    requires nonzero(source.object) requires nonzero(source.relocation_count)
    requires nonzero(source.section) requires nonzero(source.symbol)
    requires nonzero(source.relocation) requires nonzero(source.frame);
extern "C" void release(address storage) on cpu;
CombineSection section_at(address sections,u64 i) on cpu;
CombineGroup group_at(address groups,u64 i) on cpu;
void encode_section(CombineSection row,address output) on cpu;
struct CombineIssue { u64 error; CombineName name; };
CombineIssue combine_issue(CombineWorkspace workspace) on cpu;

struct CombineModuleOutput {
    address context;
    cfn<address,address,CombineName,u64,u64,u32> section;
    cfn<void,address,u64,u64> initialized;
    cfn<void,address,u64,u64,u64,u32> symbol;
    cfn<void,address,u64,u64,u64,CombineRelocation> relocation;
};
extern "C" CombineIssue module_image(CombineSource source,address local,u64 local_count,CombineModuleOutput output) on cpu
    requires nonzero(source.object) requires nonzero(source.relocation_count)
    requires nonzero(source.section) requires nonzero(source.symbol)
    requires nonzero(source.relocation) requires nonzero(source.frame)
    requires nonzero(output.section) requires nonzero(output.initialized)
    requires nonzero(output.symbol) requires nonzero(output.relocation);
