module bootstrap.call_arguments_borrow_project;
import bootstrap.call_arguments_types;
import bootstrap.call_arguments_borrows;

enum TaskBorrowProjection:u32 { Returned=0; ReturnedWithCompletion=1; Writes=2; Places=3; Initialized=4; };
enum TaskBorrowSource:u32 { Task=0; TaskOutput=1; Position=2; Storage=3; Inactive=4; Unresolved=5; Other=6; };
enum TaskBorrowAction:u32 {
    TakeReturned=0; TakeInitialized=1; ProjectCaptures=2; ProjectReturnedOwners=3;
    ProjectWrites=4; ProjectRequested=5; Keep=6; Defer=7; Omit=8;
};
struct TaskBorrowEdge {
    TaskBorrowSource kind;
    TaskBorrowProjection held;
    u32 writable;
};
void impl_project_task_borrows(
    BorrowOutputShape output, BorrowOutputShape input, TaskBorrowProjection projection,
    BorrowOutputMerge move_host, BorrowOutputDrop drop,
    address context,
    cfn<TaskBorrowEdge,address> classify,
    cfn<void,address,address,TaskBorrowAction,inout<ProjectedBorrowTrees>> emit,
    cfn<void,address,address,address> emit_pending) on cpu
    requires nonzero(output.sources.stride) requires nonzero(output.inputs.stride)
    requires nonzero(output.calls.stride) requires nonzero(output.reads.stride)
    requires nonzero(input.sources.stride)
    requires nonzero(move_host.sources.compare) requires nonzero(move_host.sources.key)
    requires nonzero(move_host.inputs.compare) requires nonzero(move_host.inputs.key)
    requires nonzero(move_host.calls.compare) requires nonzero(move_host.calls.key)
    requires nonzero(move_host.reads.compare) requires nonzero(move_host.reads.key)
    requires nonzero(move_host.clauses.both) requires nonzero(move_host.clauses.either)
    requires nonzero(move_host.clauses.canonical) requires nonzero(move_host.clauses.normalized)
    requires nonzero(drop.sources) requires nonzero(drop.inputs)
    requires nonzero(drop.calls) requires nonzero(drop.reads)
    requires nonzero(classify) requires nonzero(emit) requires nonzero(emit_pending);

enum BorrowFieldKind:u32 { Field=0; Element=1; };
enum BorrowFieldAction:u32 { Field=0; Element=1; ExpandElement=2; };
struct BorrowFieldSpan { address data; usize count; };
void impl_project_borrow_fields(
    BorrowOutputShape output, BorrowOutputShape parent, BorrowFieldSpan fields, BorrowFieldKind kind,
    BorrowOutputMerge move_host, BorrowOutputDrop drop,
    address context,
    cfn<u32,address,address> take_source,
    cfn<address,address,usize> reserve,
    cfn<u32,address,BorrowFieldAction,usize,address,address,inout<ProjectedBorrowTrees>> emit,
    cfn<void,address,address,address> emit_pending) on cpu
    requires nonzero(output.sources.stride) requires nonzero(output.inputs.stride)
    requires nonzero(output.calls.stride) requires nonzero(output.reads.stride)
    requires nonzero(parent.sources.stride)
    requires nonzero(move_host.sources.compare) requires nonzero(move_host.sources.key)
    requires nonzero(move_host.inputs.compare) requires nonzero(move_host.inputs.key)
    requires nonzero(move_host.calls.compare) requires nonzero(move_host.calls.key)
    requires nonzero(move_host.reads.compare) requires nonzero(move_host.reads.key)
    requires nonzero(move_host.clauses.both) requires nonzero(move_host.clauses.either)
    requires nonzero(move_host.clauses.canonical) requires nonzero(move_host.clauses.normalized)
    requires nonzero(drop.sources) requires nonzero(drop.inputs)
    requires nonzero(drop.calls) requires nonzero(drop.reads)
    requires nonzero(take_source) requires nonzero(reserve)
    requires nonzero(emit) requires nonzero(emit_pending);
