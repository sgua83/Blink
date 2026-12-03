module bootstrap.call_execution;
enum CallAccess:u32 {Value=0;Read=1;Write=2;InOut=3;Atomic=4;};
enum CallTarget:u32 {Cpu=0;Gpu=1;Compute=2;};
enum CallKind:u32 {Value=0;Cooperative=1;Constant=2;};
enum ArgumentKind:u32 {Other=0;Acceleration=1;Texture=2;Value=3;Dataset=4;Scoped=5;Tile=6;Atomic=7;Reference=8;};
struct Phase {u32 phase;};
struct InvokeFacts {u32 external;u32 compiled;u32 domain;u32 application;u32 entry;CallTarget target;CallTarget callee_target;CallKind kind;u32 kernel;};
enum InvokeNeed:u32 {External=0;InvalidCompiledTarget=1;Native=2;Kernel=3;Domain=4;InvalidDomain=5;InvalidCooperative=6;InvalidConstant=7;Inline=8;};
struct CooperateFacts {u32 root;u32 present;u64 arguments;u32 explicit;};
struct CooperateDeclaration {u32 present;CallKind kind;u64 parameters;};
enum CooperateNeed:u32 {InvalidRoot=0;Unknown=1;InvalidKind=2;CountMismatch=3;Arguments=4;Empty=5;Explicit=6;Specialize=7;Inline=8;Return=9;};
struct ParameterFacts {CallAccess access;u32 tile;CallKind kind;CallTarget target;u32 owns;u32 views;};
enum ParameterError:u32 {None=0;Owned=1;Tile=2;Atomic=3;};
struct InlineCursor {u64 index;u64 part;u32 phase;u32 initialization;u32 bounds;};
struct Count {u32 present;u32 value;};
struct InlineFacts {
 CallTarget target;CallTarget callee_target;CallKind kind;u32 recursive;
 u64 parameters;u64 arguments;CallAccess access;u32 dataset;u32 tile;u32 acceleration;u32 texture;u32 counted;ArgumentKind argument;CallAccess actual_access;
 Count expected_count;Count actual_count;u32 unit;u32 never;u32 result_ready;u32 result_borrows;u32 result_owns;u32 result_facts;
 u32 input_plain;u32 continuing;u64 items;u64 held;u64 positions;u32 parameter_position;u32 declared;
};
enum InlineNeed:u32 {
    Recursion=0; UnwrapScoped=1; MaterializeRead=2; Acceleration=3; DatasetType=4; DatasetWrite=5; DatasetAccess=6;
    Dataset=7; Atomic=8; ReferenceType=9; ReferenceRead=10; ReferenceWrite=11; ReferenceInOut=12; TileType=13;
    Tile=14; Value=15; EnterEnvironment=16; EnterContext=17; EnterCooperativeContext=18; InitializationInputs=19; ResultFacts=20;
    IsolateInitialization=21; Materialize=22; BoundsInputs=23; EnterPath=24; RestoreInitialization=25; MarkResult=26; PopCall=27;
    RestorePath=28; JoinPath=29; ReturnedStorage=30; RestoreEnvironment=31; InspectUpdate=32; InspectPosition=33; InsertScope=34;
    FilterInitialization=35; OutputDeclared=36; ForgetOutput=37; InitializeOutput=38; BeginProofs=39; RestoreContext=40; InvalidTarget=41;
    Native=42; InvalidRecursion=43; ResultName=44; Parameter=45; InvalidAcceleration=46; Texture=47; InvalidTexture=48;
    ParameterType=49; InvalidDatasetAccess=50; DatasetShape=51; InvalidShape=52; InvalidTileAccess=53; InvalidArgument=54; Resolve=55;
    Prove=56; Assume=57; AssignedNames=58; ResultProperties=59; OutputInputs=60; Body=61; Update=62;
    AssignProof=63; FinishScoped=64; Complete=65; Next=66; Failed=67;
};
struct BindingItem {u32 present;address value;};
struct EnvironmentHost {cfn<BindingItem,address> next;cfn<u32,address> borrows;cfn<u32,address> owns;cfn<u32,address> facts;};
struct PositionHost {cfn<u32,address,address> next;};
extern "C" InvokeNeed advance_invoke(inout Phase cursor,InvokeFacts facts) on cpu;
extern "C" CooperateNeed advance_cooperate(inout Phase cursor, CooperateFacts facts,
    address context,cfn<CooperateDeclaration,address> resolve) on cpu requires nonzero(resolve);
extern "C" ParameterError parameter_error(ParameterFacts facts) on cpu;
extern "C" InlineNeed advance_inline(inout InlineCursor cursor, inout InlineFacts facts,
    address context, cfn<u32,address,InlineNeed,u64,u64,inout<InlineFacts>> apply) on cpu requires nonzero(apply);
extern "C" u32 environment_plain(address iterator,u32 facts,EnvironmentHost host) on cpu requires nonzero(host.next) requires nonzero(host.borrows) requires nonzero(host.owns) requires nonzero(host.facts);
extern "C" u32 keep_position(address iterator,address position,PositionHost host) on cpu requires nonzero(host.next);

enum DomainParameterPhase:u32 { Start=0; Inspect=1; Texture=2; Dataset=3; Shape=4; Value=5; };
struct DomainParameterCursor { u64 index; DomainParameterPhase phase; u32 alias_conflict; };
struct DomainParameterFacts {
    ArgumentKind argument; CallAccess access; CallAccess actual_access;
    u32 dataset; u32 acceleration; u32 counted; u32 same; u32 present;
    Count expected_count; Count actual_count; CallAccess previous;
};
enum DomainParameterNeed:u32 {
    Parameter=0; Texture=1; DatasetType=2; ValueType=3; Shape=4; InvalidTexture=5; InvalidAcceleration=6;
    InvalidDataset=7; InvalidShape=8; InvalidAccess=9; InvalidValue=10; InvalidAlias=11; Complete=12;
};
enum DomainBinding:u32 { Root=0; Dataset=1; };
extern "C" DomainParameterNeed bind_domain_parameters(inout DomainParameterCursor cursor, u64 count,
    inout DomainParameterFacts facts, address context, cfn<void,address,DomainBinding,inout<DomainParameterFacts>> bind)
    on cpu requires nonzero(bind);

enum DomainCallPhase:u32 { Start=0; Root=1; Specialize=2; Bind=3; };
struct DomainCallCursor { u64 index; DomainCallPhase phase; };
struct DomainCallFacts { u64 arguments; u64 parameters; u32 domain; CallTarget target; CallTarget callee_target; u32 explicit; };
enum DomainCallNeed:u32 { InvalidDomain=0; InvalidCount=1; InvalidTarget=2; Argument=3; Explicit=4; Specialize=5; Bind=6; };
extern "C" DomainCallNeed prepare_domain_call(inout DomainCallCursor cursor, DomainCallFacts facts) on cpu;
extern "C" void domain_actuals(u64 count, address context, cfn<void,address,u64> append) on cpu requires nonzero(append);

enum DomainExecutionPhase:u32 { Start=0; Elements=1; Expanded=2; };
enum DomainExecutionNeed:u32 { Elements=0; Expand=1; InvalidLength=2; InvalidPrefix=3; Failed=4; Complete=5; };
enum DomainAction:u32 {
    Contracts=0; Lengths=1; LengthPair=2; Requirements=3; ProveElements=4; Prefix=5; Source=6;
    Compiled=7; Argument=8; Segment=9; SegmentFacts=10; Writes=11; BeginWrite=12; WriteRegion=13;
    Outputs=14; Output=15; Publish=16; Guarantees=17; Guarantee=18; Enter=19; Proved=20; Leave=21; Grants=22; Grant=23;
};
struct DomainExecutionFacts { u64 items; u64 regions; u64 stage; u64 segment_start; u64 domain; u64 count; };
extern "C" DomainExecutionNeed advance_domain_execution(inout DomainExecutionPhase phase, u32 compiled,
    inout DomainExecutionFacts facts, address context, cfn<u32,address,DomainAction,u64,inout<DomainExecutionFacts>> apply)
    on cpu requires nonzero(apply);

enum ContractQuery:u32 { ReadOnly=0; ReferenceWrites=1; };
enum ContractEffectKind:u32 { End=0; Neutral=1; Ownership=2; Resource=3; Memory=4; Dataset=5; WrittenPosition=6; };
struct ContractEffect {
    ContractEffectKind kind;
    CallAccess access;
    address borrow;
    address when;
    address written;
};
struct ContractReferenceBorrow {
    address tree;
    usize stride;
    u32 has_input;
    u32 has_call;
};
enum ContractReferenceKind:u32 { Other=0; ParameterStorage=1; ParameterPosition=2; DerivedPosition=3; };
struct ContractReferenceSource {
    ContractReferenceKind kind;
    u32 base_size;
    usize words;
    usize parts;
    address position;
    address parent;
};
struct ContractReferenceWord { u32 offset; u32 width; };
struct ContractReferenceHost {
    cfn<ContractReferenceBorrow,address> borrow;
    cfn<ContractReferenceSource,address> source;
    cfn<ContractReferenceWord,address,usize> word;
};
extern "C" bool classify_contract_access(address context, ContractQuery query,
    cfn<ContractEffect,address> next, ContractReferenceHost reference) on cpu
    requires nonzero(next) requires nonzero(reference.borrow) requires nonzero(reference.source) requires nonzero(reference.word);
extern "C" bool project_contract_memory(address effects, cfn<ContractEffect,address> next,
    bool written_values, address output, cfn<bool,address,ContractEffect> project) on cpu
    requires nonzero(next) requires nonzero(project);
