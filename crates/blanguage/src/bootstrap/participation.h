module bootstrap.participation;
import bootstrap.ast_storage;
import bootstrap.signatures;
import bootstrap.names;
import bootstrap.declarations;

struct ResolutionCatalog { address catalog; cfn<u32,address> visible; };
struct CallScope { NameBytes module_name; NameRows imports; };
struct CallInputs {
    CallScope scope;
    ResolutionCatalog records;
    ResolutionCatalog functions;
    address observed;
    cfn<void,address,NameBytes,u32> record;
};

extern "C" address create_rows(u64 count) on cpu;
extern "C" u32 plan_body(address owner,u64 ordinal,SignatureNode source,u32 compiled,u32 requirement) on cpu;
extern "C" void scan_body(address owner,u64 ordinal,SignatureNode source,CallInputs inputs) on cpu
    requires nonzero(inputs.records.visible) requires nonzero(inputs.functions.visible)
    requires nonzero(inputs.record);
extern "C" bool solve(address owner) on cpu;
extern "C" u32 read_requirement(address owner,u64 ordinal) on cpu;
extern "C" void release_rows(address owner) on cpu;
