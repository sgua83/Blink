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

struct DomainParameterCursor {u64 index;u32 phase;u32 alias_conflict;};
struct DomainParameterFacts {u64 parameters;ArgumentKind argument;CallAccess access;CallAccess actual_access;u32 dataset;u32 acceleration;u32 counted;u32 same;u32 present;Count expected_count;Count actual_count;CallAccess previous;};
enum DomainParameterNeed:u32 {Parameter=0;Texture=1;InvalidTexture=2;InvalidAcceleration=3;DatasetType=4;InvalidDataset=5;Shape=6;InvalidShape=7;InvalidAccess=8;ValueType=9;InvalidValue=10;BindData=11;BindRoot=12;InvalidAlias=13;Complete=14;};
struct DomainParameterStep {DomainParameterCursor cursor;DomainParameterNeed need;};
extern "C" DomainParameterStep domain_parameter_step(DomainParameterCursor state,DomainParameterFacts facts) on cpu;

struct DomainCallCursor {u64 index;u32 phase;};
struct DomainCallFacts {u64 arguments;u64 parameters;u32 domain;CallTarget target;CallTarget callee_target;};
enum DomainCallNeed:u32 {InvalidDomain=0;InvalidCount=1;InvalidTarget=2;Argument=3;Specialize=4;Bind=5;};
struct DomainCallStep {DomainCallCursor cursor;DomainCallNeed need;};
enum DomainInstanceNeed:u32 {Actuals=0;Explicit=1;Specialize=2;Complete=3;};
extern "C" DomainCallStep domain_call_step(DomainCallCursor state,DomainCallFacts facts) on cpu;
extern "C" DomainInstanceNeed domain_instance_step(inout Phase cursor,u32 explicit) on cpu;
extern "C" void domain_actuals(u64 count,address context,cfn<void,address,u64> append) on cpu requires nonzero(append);

struct DomainExecutionCursor {u64 index;u32 phase;};
struct DomainExecutionFacts {u64 items;u32 compiled;u32 present;u32 valid;u64 stage;u64 segment_start;u64 domain;u64 count;};
enum DomainExecutionNeed:u32 {Contracts=0;Lengths=1;LengthPair=2;InvalidLength=3;Requirements=4;Elements=5;ProveElements=6;Prefix=7;Source=8;Compiled=9;Argument=10;Segment=11;SegmentFacts=12;Writes=13;Write=14;Outputs=15;Output=16;OutputDomain=17;AppendOutput=18;Publish=19;Guarantees=20;Guarantee=21;InvalidPrefix=22;Enter=23;Expand=24;Proved=25;Leave=26;Grants=27;Grant=28;Complete=29;};
struct DomainExecutionStep {DomainExecutionCursor cursor;DomainExecutionNeed need;};
extern "C" DomainExecutionStep domain_execution_step(DomainExecutionCursor state,DomainExecutionFacts facts) on cpu;
struct DomainWriteFacts {u64 regions;u32 output;};
enum DomainWriteNeed:u32 {Proof=0;Region=1;Complete=2;};
struct DomainWriteStep {DomainExecutionCursor cursor;DomainWriteNeed need;};
extern "C" DomainWriteStep domain_write_step(DomainExecutionCursor state,DomainWriteFacts facts) on cpu;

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
    address output, cfn<bool,address,ContractEffect> project) on cpu
    requires nonzero(next) requires nonzero(project);
