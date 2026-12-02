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

extern "C" ResourceIssue generate_object(ResourceFeed feed,ResourceRoot root,ResourceHost host) on cpu
    requires nonzero(feed.row)
    requires nonzero(host.section) requires nonzero(host.definition) requires nonzero(host.relocation);
extern "C" ResourceCoff encode_object(ResourceFeed feed) on cpu requires nonzero(feed.row);
extern "C" void release_object(address data) on cpu;
extern "C" u64 module_prefix(address name,u64 length,address output) on cpu;
