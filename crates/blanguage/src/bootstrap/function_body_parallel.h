module bootstrap.function_body_parallel;
import bootstrap.ast_storage;
import bootstrap.signatures;
import bootstrap.operator_types;
import bootstrap.operator_types_builtins;
import bootstrap.function_body_types;

enum StageRootQuery:u32 { Binding=0; Scope=1; Constant=2; };
enum StageRootNeed:u32 { Bound=0; ScopeValue=1; Constant=2; Unknown=3; StaticU32=4; Number=5; Expression=6; };
struct StageRootRequest { StageRootNeed need; Text spelling; u32 bits; };
extern "C" StageRootRequest impl_route_stage_root(SignatureNode source, address context, cfn<u32,address,StageRootQuery,Text> query)
    on cpu requires nonzero(query);
enum StageForm:u32 { Invalid=0; Parallel=1; Expression=2; Let=3; If=4; For=5; Return=6; Boundary=7; };
struct StageSyntax { StageForm form; Text name; u64 expression; Optional<u64> extra; Slice body; Slice alternate; };
struct StageSequenceSource { u32 present; SignatureNode source; };
struct StageDispatch { u32 present; StageSyntax syntax; };
struct StageSequenceHost {
    cfn<StageSequenceSource,address> next;
    cfn<void,address> begin;
    cfn<void,address> outputs;
};
extern "C" StageDispatch impl_advance_stage_sequence(inout u32 started, u32 returned, address context, StageSequenceHost host)
    on cpu requires nonzero(host.next) requires nonzero(host.begin) requires nonzero(host.outputs);
enum StageControlPhase:u32 { Start=0; Annotation=1; LetValue=2; Condition=3; IfBody=4; First=5; Last=6; Iteration=7; };
struct StageControlCursor { StageControlPhase phase; u32 index; u32 last; };
struct StageControlFacts { u32 literal; u32 same_type; u32 bits; u32 returned; };
enum StageControlNeed:u32 {
    Invalid=0; BadLetName=1; BadCounterName=2; Annotation=3; LetValue=4; Condition=5; BadCondition=6; BadBoolean=7;
    IfBody=8; First=9; Last=10; BadBound=11; Iteration=12; Return=13; Complete=14;
};
enum StageControlAction:u32 {
    HasName=0; Bind=1; ConditionValue=2; IfOrigin=3; FirstValue=4; LastValue=5; BeginFor=6;
    IterationOrigin=7; ForOrigin=8; Boundary=9;
};
struct StageControlRequest { StageControlNeed need; u64 expression; Slice body; };
extern "C" StageControlRequest impl_advance_stage_control(inout StageControlCursor cursor, StageSyntax syntax,
    inout StageControlFacts facts, address context, cfn<u32,address,StageControlAction,u32,u64,inout<StageControlFacts>> apply)
    on cpu requires nonzero(apply);
struct RootEnvironmentFacts {u64 roots;u64 components;u32 kind;};
enum RootEnvironmentNeed:u32 {Entry=0;Texture=1;Acceleration=2;Data=3;Literal=4;BeginUniform=5;UniformComponent=6;BindUniform=7;Complete=8;};
extern "C" void impl_materialize_stage_roots(inout RootEnvironmentFacts facts, address context, cfn<void,address,RootEnvironmentNeed,u64,inout<RootEnvironmentFacts>> apply) on cpu requires nonzero(apply);
struct ParallelPrepareFacts {u32 present;u32 access;u32 initialized;u32 cpu;u32 known_domain;u32 domain_count;u32 known_selection;u32 selection_count;};
enum ParallelPrepareNeed:u32 {Root=0;BadRoot=1;Prefix=2;Selection=3;Initialized=4;BadSelection=5;Counts=6;BadCapacity=7;Builder=8;Frame=9;Context=10;Roots=11;Index=12;Refine=13;Name=14;BadName=15;Initialize=16;Complete=17;Failed=18;};
struct ParallelPrepareStep {ParallelPrepareNeed need;Text spelling;u64 expression;};
extern "C" ParallelPrepareStep impl_advance_parallel_prepare(u32 resumed, SignatureNode source, inout ParallelPrepareFacts facts, address context, cfn<u32,address,ParallelPrepareStep,inout<ParallelPrepareFacts>> apply) on cpu requires nonzero(apply);
struct ParallelInitializeFacts {u64 views;u64 components;u64 binding;u64 domain;u32 access;u32 present;u32 domain_access;};
enum ParallelInitializeNeed:u32 {Element=0;View=1;Component=2;Initialized=3;Mark=4;BindElement=5;Reset=6;AliasView=7;SameLength=8;Alias=9;Complete=10;};
extern "C" void impl_initialize_parallel_environment(inout ParallelInitializeFacts facts, address context, cfn<void,address,ParallelInitializeNeed,u64,u32,inout<ParallelInitializeFacts>> apply) on cpu requires nonzero(apply);
struct ParallelOutputFacts {u64 items;u64 components;u64 regions;u64 binding;u64 expected_index;u64 source_binding;u64 source_index;u64 append_output;u64 append_count;u32 access;u32 prefix;u32 selection;u32 present;u32 same_type;u32 offset;u32 bytes;u32 start;u32 end;u32 stored;};
enum ParallelOutputNeed:u32 {Old=0;Atomic=1;Component=2;Region=3;Join=4;Forget=5;Assign=6;Appends=7;Append=8;Elements=9;Element=10;Type=11;Proof=12;Complete=13;};
extern "C" void impl_produce_parallel_output(inout ParallelOutputFacts facts, address context, cfn<void,address,ParallelOutputNeed,u64,inout<ParallelOutputFacts>> apply) on cpu requires nonzero(apply);
struct ParallelEffectsFacts {u64 writes;u64 regions;u64 guarantees;u32 output;};
enum ParallelEffectsNeed:u32 {Binding=0;Output=1;Written=2;Elements=3;Grant=4;Complete=5;};
extern "C" void impl_publish_parallel_effects(inout ParallelEffectsFacts facts, address context, cfn<void,address,ParallelEffectsNeed,u64,inout<ParallelEffectsFacts>> apply) on cpu requires nonzero(apply);
struct DomainOutput {
    usize binding;
    usize domain;
    address fields;
    usize count;
    u32 has_domain;
};
struct DomainOutputs {
    address context;
    usize count;
    cfn<DomainOutput,address,usize> read;
};
extern "C" u32 impl_stage_initialized(u32 known, u32 count, usize binding, u32 word,
    DomainOutputs outputs, address context, cfn<u32,address,usize,usize> length) on cpu
    requires nonzero(outputs.read) requires nonzero(length);
struct ApplicationInitializationTarget { address scope; u32 offset; };
struct ApplicationInitializationHost {
    address context;
    cfn<ApplicationInitializationTarget,address,usize> target;
    cfn<u32,address,usize,usize> length;
    cfn<void,address,address,u32,u32> insert;
};
extern "C" void impl_initialize_application_outputs(DomainOutputs outputs, ApplicationInitializationHost host) on cpu
    requires nonzero(outputs.read) requires nonzero(host.target)
    requires nonzero(host.length) requires nonzero(host.insert);
struct PromoteStageFacts {u64 roots;u64 components;u32 access;u32 initialized;};
enum PromoteStageNeed:u32 {Root=0;Component=1;Promote=2;Complete=3;};
extern "C" void impl_promote_stage_roots(inout PromoteStageFacts facts, address context, cfn<void,address,PromoteStageNeed,u64,inout<PromoteStageFacts>> apply) on cpu requires nonzero(apply);
struct StageWriteInitFacts {u64 writes;u64 appends;u64 components;u64 binding;u64 append_output;u64 append_count;u64 selected;u32 access;u32 prefix;u32 selection;u32 local;u32 known;};
enum StageWriteInitNeed:u32 {Binding=0;Append=1;Component=2;Known=3;Word=4;Emit=5;Complete=6;};
extern "C" void impl_publish_parallel_initialization(inout StageWriteInitFacts facts, address context, cfn<void,address,StageWriteInitNeed,u64,inout<StageWriteInitFacts>> apply) on cpu requires nonzero(apply);
struct CollectiveInitFacts {u64 stages;u64 components;u64 target;u64 source;u64 count;u32 kind;u32 prefix;u32 target_word;u32 count_word;u32 offset;};
enum CollectiveInitNeed:u32 {Stage=0;Descriptor=1;Component=2;Word=3;Emit=4;Complete=5;};
struct CollectiveInitStep {CollectiveInitNeed need;u32 flags;u64 binding;u64 domain;u32 word;};
extern "C" void impl_publish_collective_initialization(inout CollectiveInitFacts facts, address context, cfn<void,address,CollectiveInitStep,u64,inout<CollectiveInitFacts>> apply) on cpu requires nonzero(apply);
struct ParallelBuildFacts {u32 prefix;u32 selection;u32 tiles;u32 frame;u32 used;u32 scope;u32 has_native;u32 native_frame;u32 uniform_bytes;};
enum ParallelBuildNeed:u32 {Prefix=0;SetPrefix=1;TileInputs=2;Body=3;Access=4;Appends=5;Initialize=6;Tiles=7;BadSparseTile=8;Selection=9;Frame=10;FrameUse=11;BindFrame=12;Scope=13;Seal=14;BindScope=15;CommitFrame=16;Facts=17;Publish=18;Failed=19;};
extern "C" ParallelBuildNeed impl_advance_parallel_build(inout u32 phase, inout ParallelBuildFacts facts, address context, cfn<u32,address,ParallelBuildNeed,u32,inout<ParallelBuildFacts>> apply) on cpu requires nonzero(apply);
extern "C" void impl_publish_parallel_stage(read ParallelBuildFacts facts, address context, cfn<void,address,ParallelBuildNeed> apply) on cpu requires nonzero(apply);
enum ParallelAccessIssue:u32 {Clear=0;AppendRead=1;CrossWrite=2;};
struct ParallelAccessResult {ParallelAccessIssue issue;usize binding;};
struct ParallelAccessBinding {usize binding;u32 present;};
struct ParallelAccessAppend {usize output;usize counter;u32 present;};
struct ParallelAccessRange {u32 start;u32 end;u32 cross;u32 present;};
struct ParallelAccessHost {
 cfn<ParallelAccessAppend,address> next_append;
 cfn<u32,address,usize> has_reads;
 cfn<ParallelAccessBinding,address> next_binding;
 cfn<ParallelAccessRange,address> next_region_read;
 cfn<ParallelAccessRange,address> next_region_write;
};
extern "C" ParallelAccessResult impl_parallel_access(address context,ParallelAccessHost host) on cpu
 requires nonzero(host.next_append) requires nonzero(host.has_reads) requires nonzero(host.next_binding)
 requires nonzero(host.next_region_read) requires nonzero(host.next_region_write);
extern "C" u32 impl_produce_parallel_relations(u64 count, address context, cfn<u32,address> apply) on cpu requires nonzero(apply);
enum StageExpressionPhase:u32 { Start=0; Custom=1; Prepared=2; Executed=3; };
struct StageExpressionState { StageExpressionPhase phase; u32 custom_map; };
enum StageExpressionAction:u32 {
    Resolve=0; BeginSegment=1; Clear=2; Sort=3; Compact=4; Reduce=5; SegmentedReduce=6;
    Scan=7; SegmentedScan=8; ResetBoundary=9; ResetFirst=10;
};
enum StageExpressionNeed:u32 {
    CustomReduce=0; CustomScan=1; CustomSegmentedScan=2; CustomSegmentedReduce=3;
    CallPrepare=4; CallExecute=5; Invalid=6; Unknown=7; Failed=8; Complete=9;
};
struct StageExpressionSyntax { Text name; Slice arguments; Optional<Slice> types; };
extern "C" StageExpressionNeed impl_advance_stage_expression(inout StageExpressionState state, SignatureNode source,
    address context, cfn<u32,address,StageExpressionAction,StageExpressionSyntax,CollectiveOperator> apply)
    on cpu requires nonzero(apply);
