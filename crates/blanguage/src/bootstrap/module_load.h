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
enum LoadFailure:u32 {
    ModuleName=22; ImportName=24; DuplicateRecord=25; InterfaceBody=26;
    MissingBody=27; Signature=28; ImplementationBody=29; DuplicateValue=30;
    ReservedRecord=184; DuplicateSet=233; MissingRequirement=270;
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
struct LoadCatalogs { address modules; address records; address functions; address type_sets; };
struct ModuleLoadHost {
    address context;
    LoadCatalogs catalogs;
    cfn<address,address,NameBytes> compiled;
    cfn<ModuleFrame,address,NameBytes,ModuleRequest,address> open;
    cfn<void,address> close;
    cfn<void,address,address> enter;
    cfn<void,address,address,address,u64,NameBytes,u32> insert_type;
    cfn<u32,address,address,address,u64,NameBytes,Optional<FunctionRef>,u32,u32> insert_function;
    cfn<void,address,address,LoadFailure,address,Span,NameBytes,NameBytes> report;
};

extern "C" ModuleResult load(ModuleLoadHost host,ModuleRequest request,NameBytes name) on cpu
    requires nonzero(host.compiled) requires nonzero(host.open) requires nonzero(host.close)
    requires nonzero(host.enter)
    requires nonzero(host.insert_type) requires nonzero(host.insert_function) requires nonzero(host.report);

enum ModuleEntry:u32 { Native=0; DomainProgram=1; Check=2; Reject=3; };
struct ModulePlan { ModuleEntry entry; u32 query_domain; u32 publish; u32 schedule; };
extern "C" ModulePlan native_module_plan(SignatureNode source,u32 compiled,u32 local,u32 domain,u32 exported,u32 explicit) on cpu;
struct ModuleBindingSource { SignatureNode source; u32 compiled; u32 local; u32 domain; u32 exported; };
struct ModuleBindingHost {
    address context;
    cfn<ModuleBindingSource,address,u64> declaration;
    cfn<void,address,u64,ModulePlan> schedule;
};
extern "C" void plan_module_bindings(u64 declarations,ModuleBindingHost host) on cpu
    requires nonzero(host.declaration) requires nonzero(host.schedule);

enum SourceMode:u32 { Automatic=0; SelectedProgram=1; Application=2; };
enum SourceRoute:u32 { Function=0; CheckDomain=1; ValidateProgram=2; Program=3; Application=4; };
extern "C" u32 source_module_entry(SignatureNode source,u32 local,u32 exported) on cpu;

struct SourcePlan { SourceRoute route; u32 schedule; u32 cpu_signature; };
struct SourceCandidate {
    NameBytes key;
    address definition;
    SignatureNode source;
    u32 compiled;
    u32 local;
    u32 exported;
    u32 domain;
    u32 selected;
};
enum SourceExpansion:u32 { Closed=0; Open=1; Failed=2; };
struct SourcePlanningHost {
    address context;
    cfn<SourceCandidate,address> next;
    cfn<u32,address,address> is_open;
    cfn<SourceExpansion,address,NameBytes,address,SourceRoute,u32> schedule;
    cfn<void,address,NameBytes> record_open;
    cfn<void,address,SourceRoute> selected;
};
extern "C" u32 plan_source_module(SourceMode mode,SourcePlanningHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.is_open) requires nonzero(host.schedule)
    requires nonzero(host.record_open) requires nonzero(host.selected);

enum SourceSignature:u32 { Absent=0; Present=1; Failed=2; };
struct SourceInstanceHost {
    address context;
    cfn<SourceSignature,address> signature;
    cfn<void,address> function;
    cfn<void,address> domain;
    cfn<void,address,u32> build_program;
    cfn<void,address> application;
};
extern "C" void compile_source_instance(SourceRoute route,u32 cpu_signature,SourceInstanceHost host) on cpu
    requires nonzero(host.signature) requires nonzero(host.function) requires nonzero(host.domain)
    requires nonzero(host.build_program) requires nonzero(host.application);

enum WorldCheck:u32 { Interface=0; TypeSet=1; Record=2; External=3; };
struct WorldSignature { SignatureNode source; u32 paired; u32 valid; u32 owns_checks; };
struct WorldJob { u64 index; WorldCheck check; };
struct WorldPreparation {
    address context;
    address functions;
    address type_sets;
    address records;
    cfn<WorldSignature,address,Entry> signature;
    cfn<u32,address,Entry,WorldCheck> owns_type;
    cfn<void,address,u32> track;
    cfn<u32,address,Entry> constant;
    cfn<void,address,address,u64> ready;
};
extern "C" u64 prepare_world(WorldPreparation host) on cpu
    requires nonzero(host.signature) requires nonzero(host.owns_type) requires nonzero(host.track)
    requires nonzero(host.constant) requires nonzero(host.ready);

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
    requires nonzero(host.compiled) requires nonzero(host.open) requires nonzero(host.close)
    requires nonzero(host.enter)
    requires nonzero(host.insert_type) requires nonzero(host.insert_function) requires nonzero(host.report);
extern "C" u32 load_captured_modules(address owners,u64 count,cfn<NameBytes,address,u64> name,ModuleLoadHost host) on cpu
    requires nonzero(name)
    requires nonzero(host.compiled) requires nonzero(host.open) requires nonzero(host.close)
    requires nonzero(host.enter)
    requires nonzero(host.insert_type) requires nonzero(host.insert_function) requires nonzero(host.report);
