module bootstrap.function_body_loops;
import bootstrap.ast_storage;
import bootstrap.function_body_types;

struct WhileCursor {u32 phase;};
struct WhileFacts {u32 initial;u32 present;u32 truth;u32 possible;u32 continuing;u32 outer;u32 condition;u32 flow;u32 next;};
enum WhileNeed:u32 {Enter=0;Writes=1;Condition=2;Empty=3;Inspect=4;Refine=5;Bounds=6;NextBound=7;Bound=8;Retain=9;Impossible=10;SaveBody=11;Natural=12;RestoreBody=13;EnterBody=14;Body=15;CheckBackedge=16;Split=17;Expand=18;Leave=19;Emit=20;};
struct WhileStep {WhileCursor cursor;WhileNeed need;u32 uniform;u32 flow;};
extern "C" WhileStep impl_while_step(WhileCursor cursor,WhileFacts facts) on cpu;
struct ForCursor {u32 phase;u32 initial;};
struct ForFacts {u32 initial;u32 minimum;u32 maximum;u32 same;u32 seeks;u32 domain;u32 present;u32 outer;u32 begin_uniform;u32 limit_uniform;u32 flow;u32 next;u32 nonempty;};
enum ForNeed:u32 {EmptyBegin=0;EmptyNext=1;EmptyInitialize=2;EmptyDone=3;Seeks=4;ClearInitialization=5;Enter=6;Cursor=7;Test=8;BodyCursor=9;RefineStart=10;Application=11;ApplicationInput=12;ApplicationBinding=13;DatasetBinding=14;TileBinding=15;ViewBinding=16;NextComponent=17;Component=18;FinishOwned=19;FinishView=20;IndexBinding=21;Install=22;Writes=23;Capture=24;Natural=25;Retain=26;EnterBody=27;Body=28;Advance=29;CheckBackedge=30;EndBody=31;IterationElements=32;ExitInitialization=33;TestEntry=34;DropNatural=35;Expand=36;Leave=37;Emit=38;};
struct ForStep {ForCursor cursor;ForNeed need;u32 uniform;u32 flow;};
extern "C" ForStep impl_for_step(ForCursor cursor,ForFacts facts) on cpu;
struct ForInputCursor {u32 phase;u32 nonempty;};
struct ForInputFacts {u32 collision;u32 range;u32 present;u32 name;u32 kind;u32 access;u32 view;u32 begin_min;u32 begin_max;u32 limit_min;u32 limit_max;u32 continuing;};
enum ForInputNeed:u32 {Collision=0;RangeBegin=1;RangeEnd=2;BeginType=3;EndType=4;ApplicationReference=5;SourceKind=6;NameBinding=7;DatasetReference=8;Zero=9;Classify=10;Application=11;Dataset=12;Tile=13;ViewExpression=14;InvalidAccess=15;InvalidSource=16;View=17;Bounds=18;Borrowed=19;Initial=20;Slot=21;Initialization=22;BindApplication=23;Loop=24;CompleteWrites=25;Complete=26;};
struct ForInputStep {ForInputCursor cursor;ForInputNeed need;};
extern "C" ForInputStep impl_for_input_step(ForInputCursor cursor,ForInputFacts facts) on cpu;
struct ForWrittenHost {address context;cfn<u32,address,u64> storage;cfn<u64,address> locals;cfn<u32,address,u64> local;};
extern "C" u32 impl_for_written(u32 unknown,u64 count,ForWrittenHost host) on cpu
 requires nonzero(host.storage) requires nonzero(host.locals) requires nonzero(host.local);
struct JumpFacts {u32 local;u32 breaking;u32 iterator;};
enum JumpNeed:u32 {Outside=0;Release=1;Break=2;Iterator=3;Advance=4;Backedge=5;Continue=6;};
struct JumpStep {LocalCursor cursor;JumpNeed need;};
extern "C" JumpStep impl_jump_step(LocalCursor cursor,JumpFacts facts) on cpu;
struct SeekFacts {SeekName requested;SeekName current;u32 iterator;u32 present;u32 outside;};
enum SeekNeed:u32 {Iterator=0;Missing=1;WrongName=2;Position=3;Type=4;Release=5;Compare=6;Break=7;Store=8;Backedge=9;Continue=10;Complete=11;};
struct SeekStep {LocalCursor cursor;SeekNeed need;};
extern "C" SeekStep impl_seek_step(LocalCursor cursor,SeekFacts facts) on cpu;
struct LoopResource {address children;usize count;u32 variant;u32 owned;};
struct LoopPayload {u32 present;LoopResource resource;};
struct LoopProgressBinding {u32 present;usize components;LoopResource entry;LoopResource current;};
struct LoopFactPair {u32 entry;u32 current;};
struct LoopProgressHost {
    cfn<LoopProgressBinding,address> next;
    cfn<LoopFactPair,address,usize> boolean_at;
    cfn<LoopPayload,address,address,usize> payload;
};
struct InitialLoopStart { u32 affected; u32 scan; };
enum InitialLoopChoice:u32 { Ordinary=0; Expand=1; Progress=2; };
extern "C" InitialLoopStart impl_initial_loop_start(address nodes, Slice body, u32 resources, u32 repeated) on cpu;
extern "C" InitialLoopChoice impl_initial_loop_writes(InitialLoopStart start, u32 repeated, usize count,
    address context, cfn<u32,address,usize,u32> classify) on cpu requires nonzero(classify);
extern "C" u32 impl_initial_loop_progress(address context, LoopProgressHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.boolean_at) requires nonzero(host.payload);
struct LoopTerminalHost {
    cfn<u32,address,usize> bounded;
    cfn<u32,address,usize,u32> project;
};
extern "C" u32 impl_loop_terminal_paths(address context,usize edges,LoopTerminalHost host) on cpu
    requires nonzero(host.bounded) requires nonzero(host.project);
enum LoopElementEdge:u32 { Repeated=0; Broken=1; };
enum LoopElementExit:u32 { Skip=0; Partial=1; Natural=2; };
struct LoopElementHost {
    cfn<void,address> seed_partial;
    cfn<void,address,LoopElementEdge> join_partial;
    cfn<void,address> finish_partial;
    cfn<u32,address,usize> add_natural;
    cfn<void,address,u32> finish_natural;
};
extern "C" LoopElementExit impl_loop_elements(address context,usize repeated,usize broken,u32 complete,u32 direct,LoopElementHost host) on cpu
    requires nonzero(host.seed_partial) requires nonzero(host.join_partial) requires nonzero(host.finish_partial)
    requires nonzero(host.add_natural) requires nonzero(host.finish_natural);
struct NaturalDatasetHost {
    cfn<void,address,usize> terminal;
    cfn<void,address,usize> repeated;
    cfn<void,address> publish_terminal;
    cfn<void,address,u32> publish_repeated;
};
extern "C" void impl_loop_natural_dataset(address context,usize edges,u32 written,u32 terminal,NaturalDatasetHost host) on cpu
    requires nonzero(host.terminal) requires nonzero(host.repeated)
    requires nonzero(host.publish_terminal) requires nonzero(host.publish_repeated);
struct NaturalScalarHost {
    cfn<u32,address,usize> header_identity;
    cfn<u32,address,usize> header_write;
    cfn<u32,address,usize,usize> repeated;
    cfn<void,address,usize> publish;
};
extern "C" void impl_loop_natural_scalar(address context,usize components,usize edges,NaturalScalarHost host) on cpu
    requires nonzero(host.header_identity) requires nonzero(host.header_write)
    requires nonzero(host.repeated) requires nonzero(host.publish);
enum LoopExitGuard:u32 { Body=0; Terminal=1; };
enum LoopTerminal:u32 { None=0; Unreachable=1; Reachable=2; };
struct LoopExitInput { usize broken; u32 natural; u32 initial; u32 range; u32 view_scope; };
struct LoopExitHost {
    cfn<LoopTerminal,address> terminal;
    cfn<void,address> history;
    cfn<void,address,LoopExitGuard> reconcile;
    cfn<void,address> close;
    cfn<usize,address,LoopExitGuard,u32> guards;
    cfn<void,address> initialize;
    cfn<void,address,u32> adopt;
    cfn<void,address,usize> merge;
    cfn<void,address,u32> publish;
};
extern "C" u32 impl_loop_exit_join(address context,LoopExitInput input,LoopExitHost host) on cpu
    requires nonzero(host.terminal) requires nonzero(host.history) requires nonzero(host.reconcile)
    requires nonzero(host.close) requires nonzero(host.guards) requires nonzero(host.initialize)
    requires nonzero(host.adopt) requires nonzero(host.merge) requires nonzero(host.publish);
struct LoopEntryDatasetHost {
    cfn<void,address,usize> independent;
    cfn<void,address,usize,u32> root;
    cfn<void,address> elements;
};
extern "C" void impl_loop_entry_dataset(address context,usize index,u32 independent,u32 zero_valid,LoopEntryDatasetHost host) on cpu
    requires nonzero(host.independent) requires nonzero(host.root) requires nonzero(host.elements);
enum LoopBackedgeKind:u32 { End=0; Other=1; Aggregate=2; Dataset=3; };
enum LoopBackedgeOwnership:u32 { Owned=0; Moved=1; Other=2; };
struct LoopBackedgeFacts { LoopBackedgeKind kind; LoopBackedgeOwnership entry; u32 same; };
enum LoopBackedgeNeed:u32 { Done=0; Compare=1; AggregateOwnership=2; DatasetOwnership=3; };
extern "C" LoopBackedgeNeed impl_loop_backedge_next(address context,cfn<LoopBackedgeFacts,address> next) on cpu
    requires nonzero(next);
struct LoopSourceHost {
    cfn<void,address,usize> seed;
    cfn<void,address,usize,usize> add_edge;
    cfn<void,address,usize> classify;
    cfn<void,address> seal;
    cfn<void,address,usize> publish;
    cfn<void,address,usize,usize> write_value;
    cfn<void,address,usize> write_resources;
};
extern "C" void impl_close_loop_sources(address context,usize inputs,usize edges,usize exits,LoopSourceHost host) on cpu
    requires nonzero(host.seed) requires nonzero(host.add_edge) requires nonzero(host.classify)
    requires nonzero(host.seal) requires nonzero(host.publish)
    requires nonzero(host.write_value) requires nonzero(host.write_resources);
