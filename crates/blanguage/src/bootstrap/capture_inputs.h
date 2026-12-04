module bootstrap.capture_inputs;
import bootstrap.names;

enum CaptureStatus:u32 { Failed=0; Ignored=1; Source=2; Provider=3; };
struct CaptureOpened { NameBytes name; address value; CaptureStatus status; };
struct CaptureImports { NameRows names; address owner; };
struct CaptureHost {
    address context;
    address entry;
    address sources;
    cfn<CaptureOpened,address,NameBytes,address> source;
    cfn<CaptureOpened,address,NameBytes,u64> open_provider;
    cfn<CaptureImports,address> module_imports;
    cfn<void,address,NameBytes,address> bind_provider;
    cfn<void,CaptureImports> close;
    cfn<u64,address,NameBytes> provider;
    cfn<u32,address,address,usize> export;
};
extern "C" u32 capture_library_namespace(NameBytes name) on cpu;
extern "C" address capture_source_path(address sources, NameBytes name) on cpu;
extern "C" i32 capture_build_inputs(CaptureHost host, usize requests) on cpu
    requires nonzero(host.source) requires nonzero(host.open_provider) requires nonzero(host.provider)
    requires nonzero(host.module_imports) requires nonzero(host.bind_provider) requires nonzero(host.close)
    requires nonzero(host.export);
extern "C" u32 capture_export_owner(CaptureHost host, address visited, NameBytes name) on cpu
    requires nonzero(host.source) requires nonzero(host.open_provider) requires nonzero(host.provider)
    requires nonzero(host.module_imports) requires nonzero(host.bind_provider) requires nonzero(host.close);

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

struct EntryCheckKey { NameBytes name; u32 route; u32 cpu_signature; };
struct EntryCheckLease { address job; u32 producer; };
struct EntryCheckHost {
    address context;
    cfn<void,address,address> produce;
    cfn<void,address,address> wait;
};

extern "C" EntryCheckLease select_entry_check(address owner, EntryCheckKey key, u32 job_bytes) on cpu;
extern "C" address finish_entry_check(EntryCheckLease lease, u32 value_offset, EntryCheckHost host) on cpu
    requires nonzero(host.produce) requires nonzero(host.wait);
extern "C" void wait_entry_check(address job) on cpu;
extern "C" void release_entry_checks(address owner, u32 value_offset, cfn<void,address> destroy) on cpu
    requires nonzero(destroy);
