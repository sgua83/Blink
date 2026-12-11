module bootstrap.module_load;
import bootstrap.ast_storage;
import bootstrap.signatures;
import bootstrap.names;
import bootstrap.declarations;

struct ModuleView {address owner;SignatureNode source;};
struct LoadInput {
    ModuleView interface;
    ModuleView implementation;
    u32 has_implementation;
    u32 compiled;
    address functions;
};
enum ModuleRequest:u32 { Entry=0; Import=1; Export=2; };

struct ModuleFrame { address owner; LoadInput input; NameRows imports; };
enum FunctionDeclarationIssue:u32 { Valid=0; InterfaceBody=1; MissingBody=2; Signature=3; };
struct FunctionDeclarations {
    address pairs;
    u64 interface_index;
    u64 implementation_index;
    FunctionDeclarationIssue issue;
};
extern "C" FunctionDeclarations prepare_function_declarations(
    ModuleView interface,ModuleView implementation,u32 has_implementation,u32 compiled) on cpu;
extern "C" void release_function_declarations(address pairs) on cpu;
struct ImportSources { SignatureNode interface; SignatureNode implementation; u32 has_implementation; };
extern "C" NameRows collect_module_imports(read ImportSources sources,u32 ordered) on cpu;
struct ModuleResult { u32 success; NameBytes name; };
struct LoadCatalogs { address modules; address records; address functions; address type_sets; address providers; };
struct ModuleLoadHost {
    address context;
    LoadCatalogs catalogs;
    cfn<ModuleFrame,address,NameBytes,ModuleRequest,address> open;
    cfn<void,address> close;
    cfn<void,address,address> enter;
    cfn<void,address,address,address,u64,NameBytes,u32> insert_type;
    cfn<u32,address,address,address,u64,NameBytes,Optional<FunctionRef>,u32,u32> insert_function;
    cfn<void,address,address,Span,u32,NameBytes> report;
};

extern "C" ModuleResult load(ModuleLoadHost host,ModuleRequest request,NameBytes name) on cpu
    requires nonzero(host.open) requires nonzero(host.close)
    requires nonzero(host.enter)
    requires nonzero(host.insert_type) requires nonzero(host.insert_function) requires nonzero(host.report);

enum ModuleEntry:u32 { Native=0; DomainProgram=1; Check=2; Reject=3; };
struct ModulePlan { ModuleEntry entry; u32 query_domain; u32 publish; u32 schedule; };
extern "C" ModulePlan native_module_plan(SignatureNode source,u32 compiled,u32 local,u32 domain,u32 exported,u32 explicit) on cpu;
struct ModuleBindingSource { SignatureNode source; u32 compiled; u32 local; u32 domain; u32 exported; };
extern "C" u64 plan_module_bindings(address sources, u64 count, address indices, address plans) on cpu;

enum SourceMode:u32 { Automatic=0; SelectedProgram=1; Application=2; };
enum SourceRoute:u32 { Function=0; CheckDomain=1; ValidateProgram=2; Program=3; Application=4; };
extern "C" u32 source_module_entry(SignatureNode source,u32 local,u32 exported) on cpu;

struct SourcePlan { SourceRoute route; u32 schedule; u32 cpu_signature; };
struct SourceFunction {
    SignatureNode source;
    u32 compiled;
    u32 local;
    u32 exported;
    u32 domain;
};
enum SourceExpansion:u32 { Closed=0; Open=1; Failed=2; };
struct SourcePlanOutcome { u32 open_public_domain; Optional<SourceRoute> selected_route; };
struct SourcePlanningHost {
    address context;
    address records;
    address record_sources;
    address functions;
    address function_inputs;
    NameBytes selected_key;
    cfn<SourceExpansion,address,NameBytes,address,SourceRoute,u32> schedule;
    cfn<void,address,NameBytes> record_open;
};
extern "C" SourcePlanOutcome plan_source_module(SourceMode mode,SourcePlanningHost host) on cpu
    requires nonzero(host.schedule) requires nonzero(host.record_open);

enum SourceStep:u32 { Signature=0; Function=1; Domain=2; ValidateProgram=3; Program=4; Application=5; };
extern "C" SourceStep source_instance_step(SourceRoute route,u32 cpu_signature,u32 signature_state) on cpu;

enum WorldCheck:u32 { Interface=0; TypeSet=1; Record=2; External=3; };
struct WorldSignature { SignatureNode source; u32 paired; u32 owns_checks; };
struct WorldJob { u64 index; WorldCheck check; };
struct WorldPlanCounts { u64 constants; u64 jobs; };
extern "C" WorldPlanCounts plan_world_checks(
    address functions,u64 function_count,
    address type_sets_owned,u64 type_set_count,
    address records_owned,u64 record_count,
    address constants_out,address jobs_out) on cpu;

struct ExportRange { Slice arguments; u64 remaining; };
struct ExportWalk {
    ModuleView syntax;
    ExportRange active;
    address parents;
    u64 depth;
    u64 capacity;
};

extern "C" ExportWalk export_walk(StorageView storage,Slice arguments) on cpu;
extern "C" NameBytes next_export_owner(inout ExportWalk walk) on cpu;
extern "C" void close_export_walk(ExportWalk walk) on cpu;
extern "C" u32 load_export_modules(StorageView storage,Slice arguments,ModuleLoadHost host) on cpu
    requires nonzero(host.open) requires nonzero(host.close)
    requires nonzero(host.enter)
    requires nonzero(host.insert_type) requires nonzero(host.insert_function) requires nonzero(host.report);
extern "C" u32 load_captured_modules(address owners,u64 count,cfn<NameBytes,address,u64> name,ModuleLoadHost host) on cpu
    requires nonzero(name)
    requires nonzero(host.open) requires nonzero(host.close)
    requires nonzero(host.enter)
    requires nonzero(host.insert_type) requires nonzero(host.insert_function) requires nonzero(host.report);
