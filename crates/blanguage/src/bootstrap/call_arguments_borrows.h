module bootstrap.call_arguments_borrows;
import bootstrap.borrow_storage;
import bootstrap.ordered_tree;
import bootstrap.call_arguments_types;

enum BorrowCallPart:u32 { Inputs=0; Calls=1; Reads=2; Sources=3; };
struct BorrowCallCounts { usize inputs; usize calls; usize reads; usize sources; };
struct BorrowCallHost {
    address context;
    cfn<void,address,BorrowCallPart> collect;
    cfn<void,address> project;
    cfn<void,address,BorrowCallPart> restore;
    cfn<void,address> map_source;
};
void impl_map_call_borrows(BorrowCallCounts counts, BorrowCallHost host) on cpu
    requires nonzero(host.collect) requires nonzero(host.project)
    requires nonzero(host.restore) requires nonzero(host.map_source);
enum TaskBorrowProjection:u32 { Returned=0; ReturnedWithCompletion=1; Writes=2; Places=3; Initialized=4; };
enum TaskBorrowSource:u32 { Task=0; TaskOutput=1; Position=2; Storage=3; Inactive=4; Unresolved=5; Other=6; };
enum TaskBorrowAction:u32 {
    TakeReturned=0; TakeInitialized=1; ProjectCaptures=2; ProjectReturnedOwners=3;
    ProjectWrites=4; ProjectRequested=5; Keep=6; Defer=7; Omit=8;
};
struct TaskBorrowEdge {
    address source;
    address condition;
    TaskBorrowSource kind;
    TaskBorrowProjection held;
    u32 writable;
};
struct TaskBorrowHost {
    address context;
    cfn<TaskBorrowEdge,address> next;
    cfn<void,address,TaskBorrowEdge,TaskBorrowAction> emit;
    cfn<void,address> emit_pending;
};
void impl_project_task_borrows(usize count, TaskBorrowProjection projection, u32 pending, TaskBorrowHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.emit) requires nonzero(host.emit_pending);
enum BorrowFieldKind:u32 { Field=0; Element=1; };
enum BorrowFieldAction:u32 { Field=0; Element=1; ExpandElement=2; };
struct BorrowFieldSpan { address data; usize count; };
struct BorrowFieldHost {
    address context;
    cfn<u32,address> next;
    cfn<address,address,usize> reserve;
    cfn<void,address,BorrowFieldAction,usize> emit;
    cfn<void,address> emit_pending;
};
void impl_project_borrow_fields(BorrowFieldSpan fields, usize count, BorrowFieldKind kind, u32 pending, BorrowFieldHost host) on cpu
    requires nonzero(host.next) requires nonzero(host.reserve) requires nonzero(host.emit) requires nonzero(host.emit_pending);
enum CallSourceKind:u32 {
    Data=0; Parameter=1; Position=2; Relation=3; Contents=4; Element=5;
    Projection=6; Task=7; TaskOutput=8; Keep=9; Missing=10;
};
enum CallSourceTaskPart:u32 { Captures=0; Initialized=1; Output=2; Completion=3; Guard=4; };
struct CallSourceShape { CallSourceKind kind; usize indices; usize outputs; usize completions; usize guards; };
struct CallSourceHost {
    address context;
    cfn<u32,address> lookup;
    cfn<u32,address> borrow;
    cfn<u32,address> identity;
    cfn<void,address,usize> index;
    cfn<void,address,CallSourceTaskPart,usize> task;
    cfn<void,address,CallSourceKind> finish;
};
void impl_bind_call_borrow_source(CallSourceShape source, CallSourceHost host) on cpu
    requires nonzero(host.lookup) requires nonzero(host.borrow) requires nonzero(host.identity)
    requires nonzero(host.index) requires nonzero(host.task) requires nonzero(host.finish);
enum OutputSourcePart:u32 { Root=0; Index=1; TaskResult=2; };
struct OutputSourceHost {
    address context;
    cfn<address,address,OutputSourcePart,usize> identity;
    cfn<void,address,OutputSourcePart,usize,address> rename;
    cfn<void,address,CallSourceKind> child;
    cfn<void,address,CallSourceTaskPart,usize> task;
};
void impl_bind_output_borrow_source(CallSourceShape source,address bindings,OutputSourceHost host) on cpu
    requires nonzero(host.identity) requires nonzero(host.rename) requires nonzero(host.child) requires nonzero(host.task);
struct BorrowLoopInput { usize level; usize index; };
i32 impl_compare_loop_borrow_key(address left,address right) on cpu;
void impl_copy_loop_borrow_key(address source,address output) on cpu;
struct BorrowSourceSelection {
    address context;
    cfn<u32,address,address> accept;
    cfn<address,address> destination;
};
void impl_union_selected_borrow_sources(BorrowEdgeGroup source,BorrowEdgeMerge host,
    BorrowSourceSelection selection) on cpu
    requires nonzero(source.stride)
    requires nonzero(host.compare) requires nonzero(host.key)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized)
    requires nonzero(selection.accept) requires nonzero(selection.destination);
struct ReadWritePaths { address written; address unwritten; };
struct BorrowOutputMerge {
    BorrowEdgeClauses clauses;
    BorrowOutputKey sources;
    BorrowOutputKey inputs;
    BorrowOutputKey calls;
    BorrowOutputKey reads;
};
void impl_merge_borrow_output(inout address remaining, ReadWritePaths paths,
    BorrowOutputShape output, BorrowOutputShape input, BorrowOutputMerge host) on cpu
    requires nonzero(output.sources.stride) requires nonzero(output.inputs.stride)
    requires nonzero(output.calls.stride) requires nonzero(output.reads.stride)
    requires nonzero(host.sources.compare) requires nonzero(host.sources.key)
    requires nonzero(host.inputs.compare) requires nonzero(host.inputs.key)
    requires nonzero(host.calls.compare) requires nonzero(host.calls.key)
    requires nonzero(host.reads.compare) requires nonzero(host.reads.key)
    requires nonzero(host.clauses.both) requires nonzero(host.clauses.either)
    requires nonzero(host.clauses.canonical) requires nonzero(host.clauses.normalized);
struct EvaluatedBorrowEdge {
    address path;
    address borrowed;
    OrderedTree owned;
};
struct BorrowExpansion { usize edge; usize end; };
void impl_merge_evaluated_borrow_edges(BorrowEdgeGroup output,usize count,address expansions,usize expanded_count,
    address context,BorrowEdgeMerge host,cfn<EvaluatedBorrowEdge,address,usize,u32> evaluate,cfn<void,address,address> move_key,
    cfn<void,address> release_key) on cpu
    requires nonzero(output.stride)
    requires nonzero(host.compare) requires nonzero(host.key) requires nonzero(host.clauses.both)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized)
    requires nonzero(evaluate) requires nonzero(move_key) requires nonzero(release_key);
void impl_restrict_borrow_output(BorrowOutputShape output,address path,cfn<address,address,address> both) on cpu
    requires nonzero(both);
struct BorrowOutputDrop {
    cfn<void,address> sources;
    cfn<void,address> inputs;
    cfn<void,address> calls;
    cfn<void,address> reads;
};
void impl_move_borrow_write(inout address remaining, ReadWritePaths paths,
    BorrowOutputShape output, BorrowOutputShape input, BorrowOutputMerge host, BorrowOutputDrop drop) on cpu
    requires nonzero(output.sources.stride) requires nonzero(output.inputs.stride)
    requires nonzero(output.calls.stride) requires nonzero(output.reads.stride)
    requires nonzero(host.sources.compare) requires nonzero(host.sources.key)
    requires nonzero(host.inputs.compare) requires nonzero(host.inputs.key)
    requires nonzero(host.calls.compare) requires nonzero(host.calls.key)
    requires nonzero(host.reads.compare) requires nonzero(host.reads.key)
    requires nonzero(host.clauses.both) requires nonzero(host.clauses.either)
    requires nonzero(host.clauses.canonical) requires nonzero(host.clauses.normalized)
    requires nonzero(drop.sources) requires nonzero(drop.inputs)
    requires nonzero(drop.calls) requires nonzero(drop.reads);
struct ProjectedBorrowTrees {
    OrderedTree sources;
    OrderedTree inputs;
    OrderedTree calls;
    OrderedTree reads;
};
void impl_project_borrow_sources(BorrowOutputShape output,BorrowEdgeGroup source,address context,
    BorrowOutputMerge host,BorrowOutputDrop drop,cfn<void,address,address,address,inout<ProjectedBorrowTrees>> map) on cpu
    requires nonzero(output.sources.stride) requires nonzero(output.inputs.stride)
    requires nonzero(output.calls.stride) requires nonzero(output.reads.stride)
    requires nonzero(host.sources.compare) requires nonzero(host.sources.key)
    requires nonzero(host.inputs.compare) requires nonzero(host.inputs.key)
    requires nonzero(host.calls.compare) requires nonzero(host.calls.key)
    requires nonzero(host.reads.compare) requires nonzero(host.reads.key)
    requires nonzero(host.clauses.both) requires nonzero(host.clauses.either)
    requires nonzero(host.clauses.canonical) requires nonzero(host.clauses.normalized)
    requires nonzero(drop.sources) requires nonzero(drop.inputs)
    requires nonzero(drop.calls) requires nonzero(drop.reads) requires nonzero(map);
void impl_replay_borrow_sources(BorrowEdgeGroup output,BorrowEdgeGroup source,address context,
    BorrowEdgeMerge host,cfn<void,address> drop,cfn<void,address,address,address,inout<OrderedTree>> read) on cpu
    requires nonzero(output.stride)
    requires nonzero(host.compare) requires nonzero(host.key) requires nonzero(host.clauses.both)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized) requires nonzero(drop) requires nonzero(read);
void impl_move_replayed_source_write(inout address remaining,ReadWritePaths paths,
    BorrowEdgeGroup output,address incoming,BorrowEdgeMerge host,cfn<void,address> drop) on cpu
    requires nonzero(output.stride)
    requires nonzero(host.compare) requires nonzero(host.key) requires nonzero(host.clauses.both)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized) requires nonzero(drop);
void impl_finish_replayed_source_history(inout address earlier,
    BorrowEdgeGroup initial,address writes,BorrowEdgeMerge host,cfn<void,address> drop) on cpu
    requires nonzero(initial.stride)
    requires nonzero(host.compare) requires nonzero(host.key) requires nonzero(host.clauses.both)
    requires nonzero(host.clauses.either) requires nonzero(host.clauses.canonical)
    requires nonzero(host.clauses.normalized) requires nonzero(drop);
void impl_finish_borrow_history(inout address earlier,
    BorrowOutputShape output, BorrowOutputShape input, BorrowOutputMerge host, BorrowOutputDrop drop) on cpu
    requires nonzero(output.sources.stride) requires nonzero(output.inputs.stride)
    requires nonzero(output.calls.stride) requires nonzero(output.reads.stride)
    requires nonzero(host.sources.compare) requires nonzero(host.sources.key)
    requires nonzero(host.inputs.compare) requires nonzero(host.inputs.key)
    requires nonzero(host.calls.compare) requires nonzero(host.calls.key)
    requires nonzero(host.reads.compare) requires nonzero(host.reads.key)
    requires nonzero(host.clauses.both) requires nonzero(host.clauses.either)
    requires nonzero(host.clauses.canonical) requires nonzero(host.clauses.normalized)
    requires nonzero(drop.sources) requires nonzero(drop.inputs)
    requires nonzero(drop.calls) requires nonzero(drop.reads);
struct BorrowOutputHost {
    address context;
    cfn<void,address,BorrowCallPart,address> collect;
    cfn<void,address> project;
    cfn<void,address,BorrowCallPart,address> restore;
    cfn<void,address,BorrowCallPart,address> rename_source;
};
void impl_bind_borrow_output(BorrowOutputShape shape,u32 rename_sources,BorrowOutputHost host) on cpu
    requires nonzero(host.collect) requires nonzero(host.project)
    requires nonzero(host.restore) requires nonzero(host.rename_source);
