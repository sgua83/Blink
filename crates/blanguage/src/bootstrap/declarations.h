module bootstrap.declarations;
import bootstrap.names;

struct Catalog { address slots; u64 capacity; u64 count; address ordered; };
struct Entry { NameBytes name; address value; };
struct Insertion { address replaced; u32 success; };
struct Resolution { NameBytes name; u64 count; address declaration; };

extern "C" Insertion insert(address catalog, NameBytes name, address value) on cpu;
enum UniqueInsertion:u32 { AllocationFailed=0; Added=1; Duplicate=2; };
extern "C" UniqueInsertion insert_unique(address catalog, NameBytes name, address value) on cpu;
address find_qualified(address catalog,NameBytes prefix,NameBytes name) on cpu;
extern "C" address find(address catalog, NameBytes name) on cpu;
extern "C" Entry entry(address node) on cpu;
extern "C" address find_compiled(address imports, address exports, NameBytes name) on cpu;
extern "C" bool seal(address catalog) on cpu;
extern "C" Entry ordered_entry(address ordered, u64 index) on cpu;
extern "C" void release(address catalog, cfn<void,address> drop_value) on cpu
    requires nonzero(drop_value);
extern "C" Resolution resolve(address catalog, NameBytes name, NameBytes module, address imports,
    u64 count, cfn<NameBytes,address,u64> import_name, cfn<u32,address> visible) on cpu
    requires nonzero(import_name) requires nonzero(visible);

extern "C" Resolution resolve_imports(address catalog,NameBytes name,NameBytes module,NameRows imports,
    cfn<u32,address> visible) on cpu requires nonzero(visible);

enum ContractDelivery:u32 { Ready=0; Encode=1; Superseded=2; };
extern "C" ContractDelivery contract_delivery(address catalog, NameBytes name, u32 compiled, u32 has_model,
    NameBytes input, address output, cfn<void,address,address,u64> append) on cpu requires nonzero(append);
