module bootstrap.native_select;
import bootstrap.bindings;
import bootstrap.native_select_types;

struct SelectRoot {BindingBytes name;BindingBytes contract;};
struct SelectRoots {address rows;u64 count;};
struct RootBinding {SelectRoots roots;BindingBytes missing;};
// Rows borrow the original names and contracts until native selection ends.
extern "C" RootBinding bind_root_contracts(address names,u64 count,address context,
    cfn<BindingBytes,address,BindingBytes> lookup) on cpu requires nonzero(lookup);
extern "C" void release_root_contracts(address rows) on cpu;
struct SelectParams {u64 native_mode;address roots;u64 root_count;u64 types;u64 programs;BindingBytes runtime_library;};
struct SelectInput {
    address sources;u64 source_count;u64 libraries;
    address runtime_symbols;u64 runtime_count;
    BindingBytes abi;u32 stack_output;u32 discard_body;
};
struct SelectHost {
    cfn<SelectExtracted,address,u64,BindingBytes> extract;
    cfn<u64,address,u64> archive;
};
extern "C" void release_selection(read SelectProduct product) on cpu;
extern "C" SelectProduct choose(SelectInput input,SelectParams params,address context,SelectHost host) on cpu
    requires nonzero(host.extract) requires nonzero(host.archive);
