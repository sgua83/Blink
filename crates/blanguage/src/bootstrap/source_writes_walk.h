module bootstrap.source_writes_walk;
import bootstrap.ast_storage;
import bootstrap.signatures;
import bootstrap.c_function;
import bootstrap.names;
import bootstrap.ordered_tree;
import bootstrap.ownership_projection;
import bootstrap.condition_evaluation;
import bootstrap.source_call;
import bootstrap.generic_bindings;
import bootstrap.source_writes_core;

enum SnapshotNeed:u32 {
    Place=0; Value=1; Ordinal=2; Initializer=3; DatasetLength=4; AddressOf=5; Position=6;
    AddressMember=7; AddressElement=8; Number=9; Boolean=10; Comparison=11; Literal=12; Missing=13;
};
enum WriteComparisonKind:u32 { Ordered=0; Equality=1; };
struct WriteComparison { WriteComparisonKind kind; u32 reverse; u32 strict; u32 negate; };
struct SnapshotSource {
    SnapshotNeed need;
    u32 value;
    usize limit;
    ExprRef query;
    ExprRef peer;
    bootstrap.ast_storage::Text text;
    Slice types;
    WriteComparison comparison;
};
SnapshotSource impl_snapshot_source(SignatureNode source,EffectBindingTable locals,BindingView bindings,
    NameBytes ordinal,ExpressionBindings uses) on cpu requires nonzero(uses.mutable_name);
enum SnapshotRootKind:u32 { Missing=0; Current=1; Element=2; };
struct SnapshotRoot { SnapshotRootKind kind; NameBytes name; NameBytes element; };
SnapshotRoot impl_snapshot_root(bootstrap.ownership_projection::Source source,EffectBindingTable locals) on cpu;
EvaluatedCondition impl_write_boolean(address left,address right,u32 any) on cpu;
ExpressionStep impl_expression_step(SignatureNode source,inout ExpressionCursor cursor,
    Access access,ExpressionBindings bindings,u32 loop_scope,EvaluatedCondition previous,u32 fact)
    on cpu requires nonzero(bindings.mutable_name);
void impl_restrict_write_position(inout EvaluatedCondition previous,EvaluatedCondition condition) on cpu;
void impl_restrict_write_path(WritePath path,inout EvaluatedCondition previous,address predicate) on cpu;
enum StatementAction:u32 { Finish=0; Expression=1; Block=2; MemoryQuery=3; Memory=4; Position=5; WhileBounds=6; Drain=7; Range=8; };
enum StatementFeedback:u32 { Discard=0; Branch=1; Range=2; Routed=3; };
struct StatementCursor {
    u64 index; u64 arm; u32 phase; StatementFeedback feedback;
    EvaluatedCondition condition; EvaluatedCondition range;
};
struct StatementStep {
    StatementAction action;
    WritePath path;
    Access access;
    ExprRef value;
    Slice body;
    bootstrap.ast_storage::Text name;
    u32 local;
    WriteComparison comparison;
};
struct DeferredWrites { LoopStorage storage; usize next; };
address impl_append_deferred_write(inout DeferredWrites writes,usize width) on cpu requires nonzero(width);
address impl_take_deferred_write(inout DeferredWrites writes,usize width) on cpu;
void impl_drop_deferred_writes(inout DeferredWrites writes,usize width,cfn<void,address> release) on cpu
    requires nonzero(release);
void impl_parallel_effect_binding(inout LoopStorage rows,SignatureNode domain,bootstrap.ast_storage::Text name) on cpu;
LoopStorage impl_copy_effect_bindings(EffectBindingTable table) on cpu;
StatementStep impl_statement_step(StorageView storage,Slice body,inout StatementCursor cursor,
    u32 current,EvaluatedCondition previous,u32 present,inout LoopStorage locals,usize outer) on cpu;
enum ElementWriteTerm:u32 { Parents=0; Index=1; Unknown=2; When=3; };
enum ElementWriteCoverage:u32 { Partial=0; Whole=1; Singleton=2; };
ElementWriteCoverage impl_begin_element_write(u32 unique, u32 exact, u32 whole, u32 singleton,
    address index, address when, address context, cfn<void,address,ElementWriteTerm,address> select) on cpu
    requires nonzero(select);
enum ElementCoverageTerm:u32 { Length=0; When=1; };
u32 impl_finish_element_write(ElementWriteCoverage coverage, address one, address when, address context,
    cfn<void,address,ElementCoverageTerm,address> include, cfn<u32,address> complete) on cpu
    requires nonzero(include) requires nonzero(complete);
enum DatasetModelAction:u32 { Replace=0; Project=1; Merge=2; };
enum DatasetWriteNeed:u32 {
    Start=0; Binding=1; Resource=2; Scope=3; Descend=4; Publish=5; Commit=6; Complete=7; Discard=8;
};
struct DatasetWriteCursor {
    usize binding;
    usize resource;
    usize scope;
    usize parent;
    DatasetWriteNeed need;
    DatasetModelAction action;
    u32 precise;
};
struct DatasetWriteFacts {
    usize bindings;
    usize resources;
    usize scopes;
    usize parents;
    usize projected;
    u32 exact;
    u32 minimum;
    u32 maximum;
    u32 present;
};
DatasetWriteCursor impl_application_dataset_write_step(DatasetWriteCursor previous,
    DatasetWriteFacts facts) on cpu;
struct WriteRoute {
    address parent;
    WritePath path;
    address predicate;
    address range;
    NameBytes name;
    ExprRef operand;
    address source;
};
enum RouteAction:u32 { Done=0; Range=1; Element=2; };
struct RoutePosition { RouteAction action; address route; };
void impl_route_move(inout EvaluatedCondition when,address next) on cpu;
RoutePosition impl_route_position(inout address next,address condition,
    bootstrap.ownership_projection::Source source) on cpu;
Optional<NameBytes> impl_dataset_write_index(SignatureNode expression,u32 dataset,NameBytes selected) on cpu;
