module bootstrap.capture_inputs;
import bootstrap.names;

enum CaptureStatus:u32 { Failed=0; Ignored=1; Opened=2; };
struct CaptureOpened { NameBytes name; CaptureStatus status; };
struct CaptureImports { address data; usize count; };
struct CaptureHost {
    address context;
    cfn<CaptureOpened,address,NameBytes> open;
    cfn<CaptureImports,address,NameBytes,u32> bind;
    cfn<NameBytes,CaptureImports,usize> ensures memory(read) name;
    cfn<void,CaptureImports> close;
    cfn<u32,address,NameBytes> provider;
    cfn<u32,address,address,usize> export;
};
extern "C" i32 capture_build_inputs(CaptureHost host, usize requests) on cpu
    requires nonzero(host.open) requires nonzero(host.bind)
    requires nonzero(host.name) requires nonzero(host.close) requires nonzero(host.export);
extern "C" u32 capture_export_owner(CaptureHost host, address visited, NameBytes name) on cpu
    requires nonzero(host.open) requires nonzero(host.bind)
    requires nonzero(host.name) requires nonzero(host.close) requires nonzero(host.provider);

extern "C" address capture_source_file(address owner, address path, u32 bytes,
    cfn<i32,address,address> compare, cfn<void,address,address> read_file) on cpu
    requires nonzero(compare) requires nonzero(read_file);
extern "C" address find_source_file(address owner, address path, u32 bytes,
    cfn<i32,address,address> compare) on cpu requires nonzero(compare);
extern "C" void release_source_files(address owner, u32 bytes, cfn<void,address> destroy) on cpu
    requires nonzero(destroy);
