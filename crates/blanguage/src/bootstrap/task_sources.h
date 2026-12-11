module bootstrap.task_sources;
import bootstrap.scalar_fold;
import codec.scalar_ranges;
import codec.ir_dataflow;

extern "C" u32 task_return_sources(address root,address identity,address output) on cpu;

struct TaskReturnSource {
    RangeRecords ranges;
    u32 active;
};
enum TaskReturnAction:u32 { Begin=0; Restrict=1; Publish=2; };
extern "C" u32 select_task_return_groups(address sources, usize count, address context, usize origin,
    cfn<void, address, TaskReturnAction, usize, u32> apply, NativeEmitter code) on cpu
    requires nonzero(code.reg) requires nonzero(code.emit) requires nonzero(apply);

struct TaskCompletionParent { address output; usize component; };
struct TaskCompletionChain { address root; address parents; usize count; };
// Every output and its source are borrowed until this synchronous replay returns.
extern "C" TaskCompletionChain collect_nested_task(address output,
    cfn<TaskCompletionParent,address> parent_of) on cpu requires nonzero(parent_of);
extern "C" void drop_nested_task(address parents) on cpu;
