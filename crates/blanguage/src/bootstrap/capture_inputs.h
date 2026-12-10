module bootstrap.capture_inputs;
import bootstrap.names;
import bootstrap.ast_storage;

enum CaptureStatus:u32 { Failed=0; Ignored=1; Source=2; Provider=3; };
struct CaptureOpened { NameBytes name; NameRows imports; CaptureStatus status; };
struct CapturePath { address value; u32 selected; };
struct CaptureExport { address owners; StorageView storage; Slice arguments; };
struct CaptureProviders { address rows; u64 count; address ids; };
struct CaptureHost {
    address context;
    address entry;
    address sources;
    address root;
    address library;
    CaptureProviders providers;
    cfn<CaptureOpened,address,NameBytes,CapturePath> source;
    cfn<CaptureOpened,address,NameBytes,u64> open_provider;
    cfn<CaptureExport,address,usize> export;
    cfn<void,address,NameBytes> export_owner;
};
extern "C" address select_capture_source(address sources,NameBytes name,address path,
    cfn<u32,address,address> same,cfn<address,address> retain) on cpu
    requires nonzero(same) requires nonzero(retain);
extern "C" CapturePath capture_import_path(address sources,address root,address library,NameBytes name) on cpu;
struct CaptureResult { i32 status; bool exports; };
extern "C" CaptureResult capture_build_inputs(CaptureHost host, usize requests) on cpu
    requires nonzero(host.source) requires nonzero(host.open_provider)
    requires nonzero(host.export) requires nonzero(host.export_owner);

extern "C" address capture_row(address owner, address key, address data, u32 bytes,
    cfn<i32,address,address> compare, cfn<void,address,address> construct) on cpu
    requires nonzero(compare) requires nonzero(construct);
extern "C" void store_capture_row(address owner, address key, address data, u32 bytes,
    cfn<i32,address,address> compare, cfn<void,address,address,u32> store) on cpu
    requires nonzero(compare) requires nonzero(store);
extern "C" address find_capture_row(address owner, address key, u32 bytes,
    cfn<i32,address,address> compare) on cpu requires nonzero(compare);
extern "C" void release_capture_rows(address owner, u32 bytes, cfn<void,address> destroy) on cpu
    requires nonzero(destroy);

enum SourceMember:u32 { Body=1; Provider=2; };
struct SourceMembers { address body; address provider; };
extern "C" address open_capture_member(inout u32 present,SourceMembers members,SourceMember member,address context,
    cfn<void,address,address> publish) on cpu requires nonzero(publish);
extern "C" address captured_body(u32 present,address body) on cpu;
extern "C" void release_captured_members(u32 present,SourceMembers members,
    cfn<void,address> drop_body,cfn<void,address> drop_provider) on cpu
    requires nonzero(drop_body) requires nonzero(drop_provider);

struct EntryCheckKey { NameBytes name; u32 route; u32 cpu_signature; };
struct EntryCheckHost {
    address context;
    cfn<void,address,address> produce;
    cfn<void,address,address> wait;
};

extern "C" address check_entry(address owner, EntryCheckKey key, u32 job_bytes, u32 value_offset, EntryCheckHost host) on cpu
    requires nonzero(host.produce) requires nonzero(host.wait);
extern "C" void wait_entry_check(address job) on cpu;
extern "C" void release_entry_checks(address owner, u32 value_offset, cfn<void,address> destroy) on cpu
    requires nonzero(destroy);
