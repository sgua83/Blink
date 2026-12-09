module bootstrap.native_resources;
import bootstrap.bindings;

struct ResourceModule { BindingBytes prefix; BindingBytes abi; u64 types; u64 programs; };
struct ResourceLocal { BindingBytes slot; BindingBytes name; };
struct ResourceRuntime { BindingBytes name; u64 used; };
struct ResourceInput {
    address modules;
    u64 module_count;
    address locals;
    u64 local_count;
    address runtime;
    u64 runtime_count;
    BindingBytes root_abi;
    BindingBytes runtime_library;
    u64 has_root_abi;
    u64 types;
    u64 programs;
};
struct ResourceStatus { u64 error; u64 at; };
struct ResourceName { BindingBytes prefix; BindingBytes suffix; };
struct ResourceHost {
    address context;
    cfn<address,address,BindingBytes,u64,u32> section;
    cfn<void,address,ResourceName,u64,u32,bool> definition;
    cfn<void,address,ResourceName,BindingBytes,u64,u64,u16> relocation;
};
struct ResourceRow { ResourceModule module; u64 present; };
struct ResourceFeed {
    address context;
    u64 count;
    cfn<ResourceRow,address,u64> ensures memory(read) row;
};
struct ResourceRoot {
    address locals;
    u64 local_count;
    address runtime;
    u64 runtime_count;
    BindingBytes abi;
    BindingBytes runtime_library;
    u64 types;
    u64 programs;
};
struct ResourceIssue { u64 error; BindingBytes prefix; };
struct ResourceCoff { BindingBytes bytes; ResourceIssue issue; u32 coff; };

struct GeneratedResourceSection {
    BindingBytes name;
    address bytes;
    u64 byte_length;
    u64 flags;
};
struct GeneratedResourceDefinition {
    BindingBytes name;
    u64 section;
    u32 value;
    u32 function;
};
struct GeneratedResourceRelocation {
    BindingBytes name;
    BindingBytes library;
    u64 section;
    u64 offset;
    u64 kind;
};
struct GeneratedResourceObject {
    ResourceIssue issue;
    address storage;
    address sections;
    u64 section_count;
    address definitions;
    u64 definition_count;
    address relocations;
    u64 relocation_count;
};

extern "C" GeneratedResourceObject generate_object(address modules,u64 module_count,ResourceRoot root) on cpu;
extern "C" void release_generated_object(address storage) on cpu;
extern "C" ResourceCoff encode_object(ResourceFeed feed) on cpu requires nonzero(feed.row);
extern "C" void release_object(address data) on cpu;
extern "C" u64 module_prefix(address name,u64 length,address output) on cpu;
