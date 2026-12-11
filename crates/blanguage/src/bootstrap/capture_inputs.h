module bootstrap.capture_inputs;
import bootstrap.names;
import bootstrap.ast_storage;

enum CaptureStatus:u32 { Failed=0; Ignored=1; Source=2; Provider=3; };
struct CaptureOpened { NameBytes name; NameRows imports; CaptureStatus status; };
struct CapturePath { NameBytes path; u32 selected; };
struct CaptureExport { address owners; StorageView storage; Slice arguments; };
struct CaptureProviders { address rows; u64 count; address ids; };
struct CaptureHost {
    address context;
    address store;
    NameBytes entry;
    NameBytes root;
    CaptureProviders providers;
    cfn<CaptureOpened,address,NameBytes,CapturePath> source;
    cfn<CaptureOpened,address,NameBytes,u64> open_provider;
    cfn<CaptureExport,address,usize> export;
    cfn<void,address,NameBytes> export_owner;
};
struct CaptureResult { i32 status; u32 exports; };
struct FileSlots { u64 header; u64 body; u64 provider; };

extern "C" address capture_store_create(NameBytes library) on cpu;
extern "C" void capture_store_release(address store) on cpu;
extern "C" NameBytes capture_store_select(address store, NameBytes name, NameBytes path) on cpu;
extern "C" CapturePath capture_store_import_path(address store, NameBytes root, NameBytes name) on cpu;
extern "C" FileSlots capture_store_file_slots(address store, NameBytes header_path) on cpu;
extern "C" void capture_store_set_file_slot(address store, NameBytes header_path, u32 field, u64 slot) on cpu;
extern "C" u64 capture_store_find_parsed(address store, NameBytes name, NameBytes text) on cpu;
extern "C" void capture_store_put_parsed(address store, NameBytes name, NameBytes text, u64 slot) on cpu;
extern "C" u64 unit_interfaces_find(address table, NameBytes name, NameBytes text) on cpu;
extern "C" void unit_interfaces_put(inout address table, NameBytes name, NameBytes text, u64 slot) on cpu;
extern "C" void unit_interfaces_release(address table) on cpu;
extern "C" CaptureResult capture_build_inputs(CaptureHost host, usize requests) on cpu
    requires nonzero(host.source) requires nonzero(host.open_provider)
    requires nonzero(host.export) requires nonzero(host.export_owner);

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
