module bootstrap.function_inputs;
import bootstrap.call_execution;
import codec.value_format;
enum Parameter:u32 {Acceleration=0;Texture=1;Dataset=2;Tile=3;Ordinary=4;};
enum DomainLayout:u32 {Accept=0;Reject=1;PlainLayout=2;};
struct DomainParameter { Parameter form; DomainLayout layout; };
enum DomainAccessError:u32 {None=0;Acceleration=1;Dataset=2;Uniform=3;};
struct DomainBinding { DomainAccessError access_error; u32 view_check; };
enum Dataset:u32 {Device=0;Owned=1;Borrowed=2;};
enum ValueForm:u32 {OwnedRead=0;AtomicParameter=1;Reference=2;Value=3;};
enum PlaceForm:u32 {CAbi=0;Native=1;LocalRead=2;LocalWrite=3;};
enum RefBody:u32 {Atomic=0;OwnedInOut=1;OwnedOutput=2;ReadContent=3;Empty=4;};
struct Mode {u32 application;u32 c_abi;u32 cooperative;};
struct Reference {u32 initialize;RefBody body;};
enum ApplicationDatasetCheck:u32 { Complete=0; Access=1; Residency=2; Initialization=3; };
struct ApplicationDatasetHost {
    address context;
    cfn<u32,address> resident;
    cfn<u32,address> initialized;
};

extern "C" bool application_dataset_permits(CallAccess actual, CallAccess required) on cpu;

extern "C" ApplicationDatasetCheck check_application_dataset(CallAccess actual, CallAccess required,
    ApplicationDatasetHost host) on cpu requires nonzero(host.resident) requires nonzero(host.initialized);

struct ApplicationInputCount { u32 value; u32 known; };
struct ApplicationBufferInput {
    address required_type;
    address actual_type;
    ApplicationInputCount required_count;
    ApplicationInputCount actual_count;
};

struct ApplicationInputCounts {
    usize lengths;
    usize buffers;
    usize arguments;
    usize uniforms;
};

struct ApplicationInputsHost {
    address context;
    cfn<u32,address,usize> same_length;
    cfn<ApplicationBufferInput,address,usize> buffer;
    cfn<address,address,usize> actual_uniform;
    cfn<address,address,usize> required_uniform;
    cfn<u32,address,address,address> same_type;
};

enum ApplicationInputCheck:u32 { Complete=0; Length=1; Type=2; Shape=3; };

extern "C" ApplicationInputCheck check_application_inputs(ApplicationInputCounts counts,
    ApplicationInputsHost host) on cpu requires nonzero(host.same_length) requires nonzero(host.buffer)
    requires nonzero(host.actual_uniform) requires nonzero(host.required_uniform) requires nonzero(host.same_type);

extern "C" u32 uniform_bytes(u32 buffers) on cpu;

struct TextureParameterType { u32 dimensions; u32 format; u32 array; };
struct TextureResourceType { u32 dimensions; u32 format; u32 count; CallAccess access; };
enum TextureBorrow:u32 { Access=0; Mismatch=1; Match=2; Length=3; };
enum TextureBindingChoice:u32 { Invalid=0; Sampled2D=2; Sampled3D=3; Storage2D=4; };
extern "C" TextureBindingChoice texture_binding(CallAccess access,TextureParameterType parameter,bool gpu) on cpu;
extern "C" TextureBorrow texture_borrow(CallAccess access, TextureParameterType parameter,
    TextureResourceType resource) on cpu;

enum TextureLength:u32 { Empty=0; Match=1; Mismatch=2; };
extern "C" TextureLength texture_length(u32 declared, u32 actual, u32 compare) on cpu;

struct UniformField { u32 size; u32 alignment; };
struct DomainBytes { u32 bytes; bool exceeded; };
extern "C" DomainBytes layout_uniforms(u32 buffers, usize count, u32 texture_row_widths, u32 limit, address context,
    cfn<UniformField,address,usize> ensures memory(read) field,
    cfn<void,address,usize,u32> place) on cpu
    requires nonzero(field) requires nonzero(place);

extern "C" Parameter parameter_form(address source,codec.value_format::Host types) on cpu
    requires nonzero(types.type_name) requires nonzero(types.argument);
extern "C" Parameter parameter_form_with_texture(address source,codec.value_format::Host types,u32 texture) on cpu
    requires nonzero(types.type_name);
extern "C" bool domain_result(u32 unit, usize arguments, u32 dataset, u32 tile, u32 view) on cpu;
extern "C" DomainParameter domain_parameter(address source,codec.value_format::Host types,CallAccess access) on cpu
    requires nonzero(types.type_name) requires nonzero(types.argument);

struct DomainInputFields { address source; Parameter form; CallAccess access; u32 bound; u32 layout; };
enum DomainPlace:u32 { Texture=0; Acceleration=1; Uniform=2; };
enum DomainQuery:u32 { Owns=0; Views=1; Size=2; Alignment=3; };
enum DomainWorkKind:u32 {
    Start=0; Resolve=1; Texture=2; Dataset=3; Done=4;
    Owned=5; Views=6; AccelerationAccess=7; DatasetAccess=8; UniformAccess=9;
};
struct DomainWork { usize index; DomainWorkKind kind; DomainBinding binding; Parameter form; u32 stride; };
struct DomainParameterHost {
    address context;
    cfn<DomainInputFields,address,usize> inspect;
    cfn<u32,address,DomainQuery> ensures memory(read) query;
    cfn<void,address,usize,DomainPlace> place;
};
extern "C" DomainWork domain_parameters(DomainWork previous,usize count,u32 gpu,DomainParameterHost host,
    codec.value_format::Host types) on cpu requires nonzero(host.inspect) requires nonzero(host.query) requires nonzero(host.place)
    requires nonzero(types.type_name) requires nonzero(types.argument);

enum DomainStage:u32 { Declaration=0; Parallel=1; };
extern "C" DomainStage domain_contracts(u32 parallel, address context,
    cfn<void,address> declaration, cfn<void,address> inherit) on cpu
    requires nonzero(declaration) requires nonzero(inherit);

enum DomainFinish:u32 { Complete=0; Error=1; RequiresModule=2; };
extern "C" DomainFinish domain_finish(usize stages, usize calls, u32 standalone, address context,
    cfn<bool,address,usize> guarantees,
    cfn<usize,address,usize> ensures memory(read) call_stage,
    cfn<void,address,usize> tail) on cpu
    requires nonzero(guarantees) requires nonzero(call_stage) requires nonzero(tail);

enum ReferenceForm:u32 { Empty=0; Whole=1; Split=2; };
struct ReferenceLayout { ReferenceForm form; usize count; };
struct ReferenceFacts { u32 array; u32 record; u32 view; u32 dataset; u32 variant; u32 enumeration; };
extern "C" ReferenceLayout reference_layout(ReferenceFacts facts,usize components,u32 c_abi) on cpu;

enum ProgramNeed:u32 { Done=0; Buffer=1; Texture=2; };
extern "C" ProgramNeed prepare_program_input(inout u32 phase,address source,codec.value_format::Host types,
    u32 texture,address context,cfn<void,address> acceleration) on cpu
    requires nonzero(acceleration) requires nonzero(types.type_name);

struct BindingCursor { u64 index; u64 data; u64 texture; u64 acceleration; u32 phase; Parameter form; };
enum BindingAction:u32 { Frame=0; Calls=1; Cooperative=2; Acceleration=3; Texture=4; Bind=5; Tile=6; BindElements=7; Resources=8; Arrays=9; Completions=10; };
enum BindingNeed:u32 { Failed=0; Dataset=1; Type=2; Ordinary=3; Elements=4; Resolve=5; Assume=6; Outputs=7; Done=8; };
struct BindingHost {
    cfn<address,address,u64> ensures memory(read) parameter;
    cfn<u32,address,BindingAction,BindingCursor> apply;
};
extern "C" BindingNeed prepare_bindings(inout BindingCursor cursor,Mode mode,u64 count,address context,BindingHost host,
    codec.value_format::Host types) on cpu requires nonzero(host.parameter) requires nonzero(host.apply)
    requires nonzero(types.type_name) requires nonzero(types.argument);
extern "C" void resource_parameters(u64 count,address context,cfn<address,address,u64> ensures memory(read) inspect,
    cfn<void,address,u64,address> publish) on cpu requires nonzero(inspect) requires nonzero(publish);

struct DatasetFacts { u32 ordinary_cpu; u32 by_value; u32 inout; };
enum DatasetAction:u32 { Access=0; Components=1; Initialize=2; Device=3; OwnedAbi=4; Rebound=5; Owned=6; Layout=7; BorrowedAbi=8; Borrowed=9; };
extern "C" u32 prepare_dataset(DatasetFacts facts,u32 resumed,address context,cfn<u64,address,DatasetAction,u64> apply) on cpu
    requires nonzero(apply);

struct OrdinaryFacts { u32 owned; u64 components; ReferenceFacts reference; };
enum OrdinaryAction:u32 {
    Register=0; ValueAbi=1; Value=2; Borrow=3; Residency=4; OwnedValue=5; PlainValue=6; AtomicParameter=7;
    Origin=8; LocalRead=9; LocalWrite=10; ReferenceWhole=11; ReferenceSplit=12; ReferenceWord=13; ReferencePlace=14;
    Initialize=15; AtomicReference=16; ReferenceType=17; ContentProof=18; EmptyProof=19; TemplateValue=20;
    OwnedReference=21; Reference=22;
};
enum OrdinaryNeed:u32 { Incoming=1; Template=2; Done=3; };
extern "C" OrdinaryNeed prepare_ordinary(u32 previous,Mode mode,CallAccess access,OrdinaryFacts facts,address context,
    cfn<void,address,OrdinaryAction,u64,ReferenceForm> apply) on cpu requires nonzero(apply);

struct CompletionFacts { u32 present; u32 nested; u64 parent; u64 component; u64 input; };
enum CompletionSource:u32 { Input=0; Returned=1; };
struct CompletionHost {
    cfn<CompletionFacts,address> next;
    cfn<u32,address,CompletionSource,u64,u64> publish;
};
extern "C" u32 prepare_completions(u64 first,address context,CompletionHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.publish);
enum ReturnAction:u32 { Inspect=0; Publish=1; };
extern "C" void prepare_return(u32 application,u32 c_abi,u32 has_result,address context,cfn<u32,address,ReturnAction> apply) on cpu
    requires nonzero(apply);

enum DatasetParameterWord:u32 { Root=0; Length=1; Stride=2; Offset=3; };
struct ApplicationParameterInput { usize root; usize length; usize scope; CallAccess access; u32 owned; u32 output; };
struct ApplicationParameterHost {
    address context;
    cfn<u32,address> frame;
    cfn<usize,address,DatasetParameterWord> register;
    cfn<usize,address> scope;
};
extern "C" ApplicationParameterInput prepare_application_dataset(CallAccess access, ApplicationParameterHost host) on cpu
    requires nonzero(host.frame) requires nonzero(host.register) requires nonzero(host.scope);

struct DatasetParameterRegisters {
    array<usize,4> registers; u32 count; DatasetParameterWord stride; DatasetParameterWord offset;
};
extern "C" DatasetParameterRegisters dataset_parameter_registers(usize root, usize length, u32 borrowed,
    address context, cfn<usize,address,DatasetParameterWord> register) on cpu requires nonzero(register);

enum InputValueKind:u32 { End=0; Other=1; Value=2; Array=3; };
enum InputStorage:u32 { Parameter=0; ArrayParameter=1; };
extern "C" void select_input_storage(address context, cfn<InputValueKind,address> next,
    cfn<bool,address> ensures memory(read) needs_place,
    cfn<void,address,InputStorage> select) on cpu
    requires nonzero(next) requires nonzero(needs_place) requires nonzero(select);

extern "C" void materialize_local_value(usize first_slot, usize slots, address registers,
    usize register_count, address context, cfn<void,address,usize,usize> store,
    cfn<void,address> initialize) on cpu
    requires nonzero(store) requires nonzero(initialize);

enum ContractPathKind:u32 {Field=1;Elements=2;Invalid=3;};
struct ContractPathPart {usize begin;usize end;ContractPathKind kind;};
struct ContractPathInfo { address parts; usize count; usize root_end; usize first_member; };
struct ContractPathRange { usize next; usize begin; usize end; u32 present; };
extern "C" ContractPathInfo read_contract_path(address text,usize length) on cpu;
extern "C" void release_contract_path(address parts) on cpu;
extern "C" ContractPathRange next_contract_member(address parts, usize count, usize start, usize length) on cpu;
extern "C" ContractPathRange next_contract_level(address parts, usize count, usize start) on cpu;
extern "C" u32 contract_path_is_length(address text, address parts, usize count) on cpu;
extern "C" usize skip_initial_contract_elements(address parts, usize count) on cpu;

enum RootLengthState:u32 { Other=0; Pair=1; InvalidKind=2; InvalidRoot=3; };
struct RootLengthInput { usize left; usize right; RootLengthState state; };
struct RootLengthFailure { usize index; RootLengthState state; };
extern "C" RootLengthFailure collect_root_lengths(usize count, address context,
    cfn<RootLengthInput,address,usize> read, cfn<void,address,usize,usize> publish) on cpu
    requires nonzero(read) requires nonzero(publish);
