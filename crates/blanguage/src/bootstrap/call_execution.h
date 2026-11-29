module bootstrap.call_execution;
enum CallAccess:u32 {Value=0;Read=1;Write=2;InOut=3;Atomic=4;};
enum CallTarget:u32 {Cpu=0;Gpu=1;Compute=2;};
enum CallKind:u32 {Value=0;Cooperative=1;Constant=2;};
enum ArgumentKind:u32 {Other=0;Acceleration=1;Texture=2;Value=3;Dataset=4;Scoped=5;Tile=6;Atomic=7;Reference=8;};
struct Phase {u32 phase;};
struct InvokeFacts {u32 external;u32 compiled;u32 domain;u32 application;u32 entry;CallTarget target;CallTarget callee_target;CallKind kind;u32 kernel;};
enum InvokeNeed:u32 {External=0;InvalidCompiledTarget=1;Native=2;Kernel=3;Domain=4;InvalidDomain=5;InvalidCooperative=6;InvalidConstant=7;Inline=8;};
struct CooperateFacts {u32 root;u32 name;CallKind kind;u64 arguments;u64 parameters;u32 present;u32 explicit;};
enum CooperateNeed:u32 {InvalidRoot=0;Resolve=1;Unknown=2;InvalidKind=3;CountMismatch=4;Arguments=5;Empty=6;Explicit=7;Specialize=8;Inline=9;Return=10;};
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
 InvalidTarget=0;Recursion=1;Native=2;InvalidRecursion=3;ResultName=4;Parameter=5;UnwrapScoped=6;MaterializeRead=7;Acceleration=8;InvalidAcceleration=9;Texture=10;InvalidTexture=11;ParameterType=12;
 DatasetType=13;InvalidDatasetAccess=14;DatasetWrite=15;DatasetAccess=16;DatasetShape=17;InvalidShape=18;Dataset=19;Atomic=20;ReferenceType=21;ReferenceRead=22;ReferenceWrite=23;ReferenceInOut=24;TileType=25;InvalidTileAccess=26;Tile=27;Value=28;InvalidArgument=29;
 Resolve=30;Prove=31;Assume=32;EnterEnvironment=33;AssignedNames=34;EnterContext=35;InitializationInputs=36;ResultProperties=37;IsolateInitialization=38;Materialize=39;OutputInputs=40;BoundsInputs=41;EnterPath=42;Body=43;RestoreInitialization=44;MarkResult=45;PopCall=46;RestorePath=47;JoinPath=48;ReturnedStorage=49;Update=50;RestoreEnvironment=51;InspectUpdate=52;InspectPosition=53;InsertScope=54;FilterInitialization=55;OutputDeclared=56;ForgetOutput=57;InitializeOutput=58;BeginProofs=59;AssignProof=60;RestoreContext=61;FinishScoped=62;Complete=63;ResultFacts=64;EnterCooperativeContext=65;Next=66;
};
struct InlineStep {InlineCursor cursor;InlineNeed need;};
struct BindingItem {u32 present;address value;};
struct EnvironmentHost {cfn<BindingItem,address> next;cfn<u32,address> borrows;cfn<u32,address> owns;cfn<u32,address> facts;};
struct PositionHost {cfn<u32,address,address> next;};
extern "C" Phase invoke_start() on cpu;
extern "C" InvokeNeed invoke_step(inout Phase cursor,InvokeFacts facts) on cpu;
extern "C" Phase cooperate_start() on cpu;
extern "C" CooperateNeed cooperate_step(inout Phase cursor,CooperateFacts facts) on cpu;
extern "C" ParameterError parameter_error(ParameterFacts facts) on cpu;
extern "C" InlineCursor inline_start() on cpu;
extern "C" InlineStep inline_step(InlineCursor state,InlineFacts facts) on cpu;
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
