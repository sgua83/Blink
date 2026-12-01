module bootstrap.capture_inputs;
import bootstrap.names;

enum CaptureStatus:u32 { Failed=0; Ignored=1; Source=2; Provider=3; };
struct CaptureOpened { NameBytes name; address value; CaptureStatus status; };
struct CaptureImports { address data; usize count; };
struct CaptureHost {
    address context;
    cfn<CaptureOpened,address,NameBytes> open;
    cfn<CaptureImports,address> source_imports;
    cfn<CaptureImports,address,NameBytes,address,u32> bind_provider;
    cfn<NameBytes,CaptureImports,usize> ensures memory(read) name;
    cfn<void,CaptureImports> close;
    cfn<u32,address,NameBytes> provider;
    cfn<u32,address,address,usize> export;
};
extern "C" i32 capture_build_inputs(CaptureHost host, usize requests) on cpu
    requires nonzero(host.open) requires nonzero(host.source_imports) requires nonzero(host.bind_provider)
    requires nonzero(host.name) requires nonzero(host.close) requires nonzero(host.export);
extern "C" u32 capture_export_owner(CaptureHost host, address visited, NameBytes name) on cpu
    requires nonzero(host.open) requires nonzero(host.source_imports) requires nonzero(host.bind_provider)
    requires nonzero(host.name) requires nonzero(host.close) requires nonzero(host.provider);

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
